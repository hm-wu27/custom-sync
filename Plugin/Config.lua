--[[
    Config.lua - Centralized configuration for Custom Sync
    
    This module provides a single source of truth for all configurable values,
    eliminating duplication between Poller and Serializer modules.
]]

local Config = {}

-- Network Configuration
Config.DEFAULT_HOST = "localhost"
Config.DEFAULT_PORT = 8080

-- Authentication (must match SYNC_API_KEY env var in middleware)
Config.API_KEY = "custom-sync-dev-key"

-- Current runtime values (can be changed via settings)
Config.Host = Config.DEFAULT_HOST
Config.Port = Config.DEFAULT_PORT

-- URLs
function Config.getBaseUrl()
    return string.format("http://%s:%d", Config.Host, Config.Port)
end

function Config.getPollUrl()
    return Config.getBaseUrl() .. "/poll"
end

function Config.getPushUrl()
    return Config.getBaseUrl() .. "/push"
end

-- Timing Configuration
Config.POLL_INTERVAL = 1 -- seconds between polls
Config.AUTO_SYNC_DEBOUNCE = 2 -- seconds to wait before auto-syncing after changes
Config.MAX_BACKOFF = 30 -- maximum seconds for exponential backoff

-- Performance Configuration
Config.HASH_MAX_CHARS = 10000 -- maximum characters to hash for change detection

-- Services to scan for scripts
Config.SERVICE_WHITELIST = {
    "ReplicatedFirst",
    "ReplicatedStorage",
    "ServerScriptService",
    "ServerStorage",
    "StarterGui",
    "StarterPlayer",
    "SoundService",
}

return Config
