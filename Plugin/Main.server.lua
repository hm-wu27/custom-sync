-- Print startup message early for debugging
print("Custom Sync Plugin Loading...")

local Config = require(script.Parent.Config)
local Poller = require(script.Parent.Poller)
local Serializer = require(script.Parent.Serializer)
local Reconciler = require(script.Parent.Reconciler)
local StatusOverlay = require(script.Parent.StatusOverlay)
local ObjectSyncOverlay = require(script.Parent.ObjectSyncOverlay)
local MainWidget = require(script.Parent.MainWidget)

local lastPoll = 0

-- Use plugin-scoped variable instead of _G to prevent conflicts with other plugins
local customSyncEnabled = false

-- Main widget reference
local mainWidgetOpen = false

-- Load saved settings for host/port using centralized setters
local function loadSettings()
	if plugin then
		local savedHost = plugin:GetSetting("CustomSync_Host")
		local savedPort = plugin:GetSetting("CustomSync_Port")

		if savedHost and savedHost ~= "" then
			Poller.setHost(savedHost)
			Serializer.setHost(savedHost)
		end

		if savedPort and type(savedPort) == "number" and savedPort > 0 then
			Poller.setPort(savedPort)
			Serializer.setPort(savedPort)
		end

		print(string.format("Custom Sync: Using %s:%d", Config.Host, Config.Port))
	end
end

local function saveSettings(host, port)
	if plugin then
		plugin:SetSetting("CustomSync_Host", host)
		plugin:SetSetting("CustomSync_Port", port)

		Poller.setHost(host)
		Poller.setPort(port)
		Serializer.setHost(host)
		Serializer.setPort(port)

		print(string.format("Custom Sync: Settings saved - %s:%d", host, port))
	end
end

-- Toggle sync function (called from MainWidget)
local function toggleSync()
	customSyncEnabled = not customSyncEnabled
	MainWidget.setSyncEnabled(customSyncEnabled)
	print("Custom Sync: " .. (customSyncEnabled and "Enabled" or "Disabled"))

	-- Update status overlay when sync is toggled
	if not customSyncEnabled and StatusOverlay then
		StatusOverlay.setStatus(StatusOverlay.STATUS.IDLE, "Sync Disabled")
	end
end

-- Push to disk function (called from MainWidget)
local function pushToDisk()
	-- Enable sync if it wasn't already
	if not customSyncEnabled then
		customSyncEnabled = true
		MainWidget.setSyncEnabled(true)
		print("Custom Sync: Enabled via Push To Disk")
	end
	Serializer.sync()
end

-- Load settings on startup
loadSettings()

if plugin then
	local toolbar = plugin:CreateToolbar("Custom Sync")

	-- Single button to open/close the main widget
	local mainButton = toolbar:CreateButton("Custom Sync", "Open Custom Sync Panel", "rbxassetid://0")
	
	-- Create the main widget
	MainWidget.create(plugin)
	
	-- Wire up MainWidget callbacks
	MainWidget.onToggleSync = toggleSync
	MainWidget.onPushToDisk = pushToDisk
	MainWidget.onSettingsSaved = saveSettings
	
	-- Wire up the overlays to Poller and Serializer modules
	Poller.StatusOverlay = StatusOverlay
	Serializer.StatusOverlay = StatusOverlay
	Serializer.ObjectSyncOverlay = ObjectSyncOverlay
	Reconciler.ObjectSyncOverlay = ObjectSyncOverlay
	
	-- Main button click handler
	mainButton.Click:Connect(function()
		mainWidgetOpen = MainWidget.toggle()
		mainButton:SetActive(mainWidgetOpen)
	end)
	
	mainButton:SetActive(mainWidgetOpen)
	
	-- Set initial sync state in UI
	MainWidget.setSyncEnabled(customSyncEnabled)
	
	-- Set initial status
	if customSyncEnabled then
		StatusOverlay.setStatus(StatusOverlay.STATUS.IDLE, "Starting...")
	else
		StatusOverlay.setStatus(StatusOverlay.STATUS.IDLE, "Sync Disabled")
	end
end


game:GetService("RunService").Heartbeat:Connect(function(dt)
	if not customSyncEnabled then return end

	lastPoll += dt
	if lastPoll >= Config.POLL_INTERVAL then
		lastPoll = 0
		-- Respect exponential backoff
		if Poller.shouldPoll() then
			Poller.poll()
		end
	end
end)

-- Auto-Sync Logic (Scripts Only)
local syncTask = nil

-- Track script connections to prevent memory leak
local scriptConnections = {} -- [script] = connection

local function requestSync()
	if not customSyncEnabled then return end

	-- Prevent sync loop if change comes from disk (Reconciler)
	if Reconciler.IsReconciling then return end

	-- Safe cancel of existing task
	if syncTask then
		pcall(task.cancel, syncTask)
		syncTask = nil
	end

	syncTask = task.delay(Config.AUTO_SYNC_DEBOUNCE, function()
		syncTask = nil
		print("Auto-Syncing changes to Disk...")
		Serializer.incrementalSync()
	end)
end

local function onScriptDescendantAdded(descendant)
	if descendant:IsA("LuaSourceContainer") then
		requestSync() -- New script added

		-- Track connection for cleanup
		local connection = descendant.Changed:Connect(function(prop)
			if prop == "Source" or prop == "Name" or prop == "Parent" then
				requestSync()
			end
		end)
		scriptConnections[descendant] = connection
	end
end

-- FIX: Cleanup connection AND Serializer cache when script is removed
-- Handles reparenting: if script moves between whitelisted services, we defer cleanup
local function onScriptDescendantRemoving(descendant)
	if descendant:IsA("LuaSourceContainer") then
		-- Defer check to see if this is a reparent or actual removal
		-- When reparenting, the script still exists after the removing event
		task.defer(function()
			-- Check if the script still has a parent (reparented, not destroyed)
			if descendant.Parent then
				-- Script was reparented - check if it moved to a whitelisted service
				local isInWhitelistedService = false
				for _, serviceName in ipairs(Config.SERVICE_WHITELIST) do
					local service = game:GetService(serviceName)
					if service and descendant:IsDescendantOf(service) then
						isInWhitelistedService = true
						break
					end
				end

				if isInWhitelistedService then
					-- Reparented within tracked services - reconnect if needed
					if not scriptConnections[descendant] then
						local connection = descendant.Changed:Connect(function(prop)
							if prop == "Source" or prop == "Name" or prop == "Parent" then
								requestSync()
							end
						end)
						scriptConnections[descendant] = connection
					end
					requestSync() -- Sync the move
					return
				end
			end

			-- Script was either destroyed or moved outside whitelisted services
			-- Disconnect and clean up the connection
			if scriptConnections[descendant] then
				scriptConnections[descendant]:Disconnect()
				scriptConnections[descendant] = nil
			end

			-- Clean up Serializer's tracking for this instance (prevents memory leak)
			if ObjectSyncOverlay then
				ObjectSyncOverlay.clearObjectState(descendant)
			end
			Serializer.cleanupInstance(descendant)

			requestSync() -- Script removed

		end)
	else
		-- Check if any tracked scripts are inside this removed descendant
		-- This handles cases where a Folder/Model containing scripts is deleted
		local foundTrackedScript = false
		for scriptInstance, _ in pairs(scriptConnections) do
			-- Use pcall in case instance is invalid
			local success, isDescendant = pcall(function() 
				return scriptInstance:IsDescendantOf(descendant) 
			end)

			if success and isDescendant then
				foundTrackedScript = true
				-- Clean up this script
				-- Don't need to defer check because if the container is removed, the scripts are definitely gone

				-- Clean up connection
				if scriptConnections[scriptInstance] then
					scriptConnections[scriptInstance]:Disconnect()
					scriptConnections[scriptInstance] = nil
				end

				-- Clean up Serializer tracking
				if ObjectSyncOverlay then
					ObjectSyncOverlay.clearObjectState(scriptInstance)
				end
				Serializer.cleanupInstance(scriptInstance)
			end
		end

		if foundTrackedScript then
			requestSync() -- Sync the removals
		end
	end
end

local function setupAutoSync()
	for _, serviceName in ipairs(Config.SERVICE_WHITELIST) do
		local service = game:GetService(serviceName)
		if service then
			-- Listen for new scripts
			service.DescendantAdded:Connect(onScriptDescendantAdded)
			service.DescendantRemoving:Connect(onScriptDescendantRemoving)

			-- Hook into existing scripts
			for _, desc in ipairs(service:GetDescendants()) do
				onScriptDescendantAdded(desc)
			end
		end
	end
end

setupAutoSync()

-- Final startup confirmation
print("Custom Sync Plugin Running!")
