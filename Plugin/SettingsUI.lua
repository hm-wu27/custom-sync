--[[
    SettingsUI.lua - Settings Panel Component
    
    Provides a UI Frame for configuring middleware host and port.
    Designed to be embedded within a parent frame (MainWidget).
]]

local Config = require(script.Parent.Config)
local Poller = require(script.Parent.Poller)
local Serializer = require(script.Parent.Serializer)

local SettingsUI = {}

-- Colors matching the design system
local COLORS = {
    BACKGROUND = Color3.fromRGB(46, 46, 46),
    INPUT_BG = Color3.fromRGB(60, 60, 60),
    TEXT = Color3.fromRGB(255, 255, 255),
    TEXT_DIM = Color3.fromRGB(200, 200, 200),
    TEXT_MUTED = Color3.fromRGB(150, 150, 150),
    PRIMARY = Color3.fromRGB(0, 162, 255),
    PRIMARY_HOVER = Color3.fromRGB(0, 140, 220),
    SUCCESS = Color3.fromRGB(0, 180, 100),
}

-- State
SettingsUI.frame = nil
SettingsUI.hostBox = nil
SettingsUI.portBox = nil
SettingsUI.statusLabel = nil
SettingsUI.saveButton = nil

-- Callback for when settings are saved
SettingsUI.onSettingsSaved = nil

-- Create the settings UI frame
function SettingsUI.createFrame(parentFrame)
    if SettingsUI.frame then
        return SettingsUI.frame
    end

    -- Main container frame
    local mainFrame = Instance.new("Frame")
    mainFrame.Name = "SettingsFrame"
    mainFrame.Size = UDim2.new(1, 0, 1, 0)
    mainFrame.BackgroundColor3 = COLORS.BACKGROUND
    mainFrame.BorderSizePixel = 0
    mainFrame.Parent = parentFrame
    SettingsUI.frame = mainFrame

    local padding = Instance.new("UIPadding")
    padding.PaddingTop = UDim.new(0, 16)
    padding.PaddingBottom = UDim.new(0, 16)
    padding.PaddingLeft = UDim.new(0, 16)
    padding.PaddingRight = UDim.new(0, 16)
    padding.Parent = mainFrame

    local layout = Instance.new("UIListLayout")
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Padding = UDim.new(0, 12)
    layout.Parent = mainFrame

    -- Title Label
    local titleLabel = Instance.new("TextLabel")
    titleLabel.Name = "TitleLabel"
    titleLabel.Size = UDim2.new(1, 0, 0, 28)
    titleLabel.BackgroundTransparency = 1
    titleLabel.Text = "⚙️ Middleware Connection"
    titleLabel.TextColor3 = COLORS.TEXT
    titleLabel.TextSize = 18
    titleLabel.Font = Enum.Font.GothamBold
    titleLabel.TextXAlignment = Enum.TextXAlignment.Left
    titleLabel.LayoutOrder = 1
    titleLabel.Parent = mainFrame

    -- Host Section
    local hostLabel = Instance.new("TextLabel")
    hostLabel.Name = "HostLabel"
    hostLabel.Size = UDim2.new(1, 0, 0, 18)
    hostLabel.BackgroundTransparency = 1
    hostLabel.Text = "Host"
    hostLabel.TextColor3 = COLORS.TEXT_DIM
    hostLabel.TextSize = 14
    hostLabel.Font = Enum.Font.GothamMedium
    hostLabel.TextXAlignment = Enum.TextXAlignment.Left
    hostLabel.LayoutOrder = 2
    hostLabel.Parent = mainFrame

    local hostBox = Instance.new("TextBox")
    hostBox.Name = "HostBox"
    hostBox.Size = UDim2.new(1, 0, 0, 36)
    hostBox.BackgroundColor3 = COLORS.INPUT_BG
    hostBox.BorderSizePixel = 0
    hostBox.Text = Config.Host
    hostBox.PlaceholderText = "localhost"
    hostBox.TextColor3 = COLORS.TEXT
    hostBox.PlaceholderColor3 = COLORS.TEXT_MUTED
    hostBox.TextSize = 14
    hostBox.Font = Enum.Font.GothamMedium
    hostBox.ClearTextOnFocus = false
    hostBox.LayoutOrder = 3
    hostBox.Parent = mainFrame
    SettingsUI.hostBox = hostBox

    local hostBoxCorner = Instance.new("UICorner")
    hostBoxCorner.CornerRadius = UDim.new(0, 6)
    hostBoxCorner.Parent = hostBox

    local hostBoxPadding = Instance.new("UIPadding")
    hostBoxPadding.PaddingLeft = UDim.new(0, 12)
    hostBoxPadding.PaddingRight = UDim.new(0, 12)
    hostBoxPadding.Parent = hostBox

    -- Port Section
    local portLabel = Instance.new("TextLabel")
    portLabel.Name = "PortLabel"
    portLabel.Size = UDim2.new(1, 0, 0, 18)
    portLabel.BackgroundTransparency = 1
    portLabel.Text = "Port"
    portLabel.TextColor3 = COLORS.TEXT_DIM
    portLabel.TextSize = 14
    portLabel.Font = Enum.Font.GothamMedium
    portLabel.TextXAlignment = Enum.TextXAlignment.Left
    portLabel.LayoutOrder = 4
    portLabel.Parent = mainFrame

    local portBox = Instance.new("TextBox")
    portBox.Name = "PortBox"
    portBox.Size = UDim2.new(1, 0, 0, 36)
    portBox.BackgroundColor3 = COLORS.INPUT_BG
    portBox.BorderSizePixel = 0
    portBox.Text = tostring(Config.Port)
    portBox.PlaceholderText = "8080"
    portBox.TextColor3 = COLORS.TEXT
    portBox.PlaceholderColor3 = COLORS.TEXT_MUTED
    portBox.TextSize = 14
    portBox.Font = Enum.Font.GothamMedium
    portBox.ClearTextOnFocus = false
    portBox.LayoutOrder = 5
    portBox.Parent = mainFrame
    SettingsUI.portBox = portBox

    local portBoxCorner = Instance.new("UICorner")
    portBoxCorner.CornerRadius = UDim.new(0, 6)
    portBoxCorner.Parent = portBox

    local portBoxPadding = Instance.new("UIPadding")
    portBoxPadding.PaddingLeft = UDim.new(0, 12)
    portBoxPadding.PaddingRight = UDim.new(0, 12)
    portBoxPadding.Parent = portBox

    -- Save Button
    local saveButton = Instance.new("TextButton")
    saveButton.Name = "SaveButton"
    saveButton.Size = UDim2.new(1, 0, 0, 40)
    saveButton.BackgroundColor3 = COLORS.PRIMARY
    saveButton.BorderSizePixel = 0
    saveButton.Text = "💾 Save Settings"
    saveButton.TextColor3 = COLORS.TEXT
    saveButton.TextSize = 14
    saveButton.Font = Enum.Font.GothamBold
    saveButton.LayoutOrder = 6
    saveButton.Parent = mainFrame
    SettingsUI.saveButton = saveButton

    local saveButtonCorner = Instance.new("UICorner")
    saveButtonCorner.CornerRadius = UDim.new(0, 6)
    saveButtonCorner.Parent = saveButton

    -- Save button hover effect
    saveButton.MouseEnter:Connect(function()
        saveButton.BackgroundColor3 = COLORS.PRIMARY_HOVER
    end)

    saveButton.MouseLeave:Connect(function()
        saveButton.BackgroundColor3 = COLORS.PRIMARY
    end)

    -- Save button click handler
    saveButton.MouseButton1Click:Connect(function()
        SettingsUI.saveSettings()
    end)

    -- Status Label (shows current connection)
    local statusLabel = Instance.new("TextLabel")
    statusLabel.Name = "StatusLabel"
    statusLabel.Size = UDim2.new(1, 0, 0, 18)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = string.format("Current: %s:%d", Config.Host, Config.Port)
    statusLabel.TextColor3 = COLORS.TEXT_MUTED
    statusLabel.TextSize = 12
    statusLabel.Font = Enum.Font.Gotham
    statusLabel.TextXAlignment = Enum.TextXAlignment.Center
    statusLabel.LayoutOrder = 7
    statusLabel.Parent = mainFrame
    SettingsUI.statusLabel = statusLabel

    return mainFrame
end

-- Save settings from the UI
function SettingsUI.saveSettings()
    local newHost = SettingsUI.hostBox.Text
    local newPort = tonumber(SettingsUI.portBox.Text)

    if not newHost or newHost == "" then
        warn("Custom Sync: Invalid host - using default")
        newHost = Config.DEFAULT_HOST
        SettingsUI.hostBox.Text = newHost
    end

    if not newPort or newPort <= 0 or newPort > 65535 then
        warn("Custom Sync: Invalid port - using default")
        newPort = Config.DEFAULT_PORT
        SettingsUI.portBox.Text = tostring(newPort)
    end

    -- Update modules
    Poller.setHost(newHost)
    Poller.setPort(newPort)
    Serializer.setHost(newHost)
    Serializer.setPort(newPort)

    print(string.format("Custom Sync: Settings saved - %s:%d", newHost, newPort))

    -- Update status label
    if SettingsUI.statusLabel then
        SettingsUI.statusLabel.Text = string.format("Current: %s:%d", newHost, newPort)
    end

    -- Call the onSettingsSaved callback if provided (for plugin to persist)
    if SettingsUI.onSettingsSaved then
        SettingsUI.onSettingsSaved(newHost, newPort)
    end

    -- Visual feedback
    local saveButton = SettingsUI.saveButton
    if saveButton then
        saveButton.Text = "✅ Saved!"
        saveButton.BackgroundColor3 = COLORS.SUCCESS
        task.delay(1.5, function()
            if saveButton and saveButton.Parent then
                saveButton.Text = "💾 Save Settings"
                saveButton.BackgroundColor3 = COLORS.PRIMARY
            end
        end)
    end
end

-- Refresh the UI with current config values
function SettingsUI.refresh()
    if SettingsUI.hostBox then
        SettingsUI.hostBox.Text = Config.Host
    end
    if SettingsUI.portBox then
        SettingsUI.portBox.Text = tostring(Config.Port)
    end
    if SettingsUI.statusLabel then
        SettingsUI.statusLabel.Text = string.format("Current: %s:%d", Config.Host, Config.Port)
    end
end

-- Set visibility
function SettingsUI.setVisible(visible)
    if SettingsUI.frame then
        SettingsUI.frame.Visible = visible
        if visible then
            SettingsUI.refresh()
        end
    end
end

return SettingsUI
