local HttpService = game:GetService("HttpService")
local Config = require(script.Parent.Config)
local Reconciler = require(script.Parent.Reconciler)

local Poller = {}

-- StatusOverlay reference (set by Main.server.lua after creation)
Poller.StatusOverlay = nil

-- Use centralized Config module for host/port
-- Exposed for backward compatibility with Main.server.lua settings loading
Poller.Host = Config.Host
Poller.Port = Config.Port

-- Sync Host/Port changes with Config module
function Poller.setHost(host)
    Poller.Host = host
    Config.Host = host
end

function Poller.setPort(port)
    Poller.Port = port
    Config.Port = port
end

function Poller.getBaseUrl()
    return Config.getBaseUrl()
end

function Poller.getPollUrl()
    return Config.getPollUrl()
end

-- Exponential backoff for connection failures
local failCount = 0
local lastBackoffWarn = 0

function Poller.poll()
    local requestUrl = Poller.getPollUrl() .. "?placeId=" .. game.PlaceId
    
    -- Notify status overlay that poll is starting
    if Poller.StatusOverlay then
        Poller.StatusOverlay.onPollStart()
    end
    
    local success, response = pcall(function()
        local result = HttpService:RequestAsync({
            Url = requestUrl,
            Method = "GET",
            Headers = {
                ["X-API-Key"] = Config.API_KEY
            }
        })
        return result.Body
    end)
    
    if success then
        -- Reset fail count on success
        if failCount > 0 then
            print("Custom Sync: Connection restored!")
        end
        failCount = 0
        
        local changes = HttpService:JSONDecode(response)
        local changeCount = #changes
        
        if changeCount > 0 then
            print("Received " .. changeCount .. " changes.")
            Reconciler.reconcile(changes)
        end
        
        -- Notify status overlay of success
        if Poller.StatusOverlay then
            Poller.StatusOverlay.onPollSuccess(changeCount)
        end
    else
        -- HIGH FIX: Exponential backoff to prevent spam when middleware is down
        failCount += 1
        local backoff = math.min(2 ^ failCount, Config.MAX_BACKOFF)
        
        -- Notify status overlay of failure
        local errorMsg = tostring(response):sub(1, 50) -- Truncate long errors
        if Poller.StatusOverlay then
            Poller.StatusOverlay.onPollError(errorMsg)
        end
        
        -- Only warn on first failure and periodically (every 30 seconds)
        local now = os.clock()
        if failCount == 1 then
            warn("Custom Sync: Connection to middleware lost. Will retry with backoff.")
            lastBackoffWarn = now
        elseif now - lastBackoffWarn >= 30 then
            warn("Custom Sync: Still unable to connect to middleware...")
            lastBackoffWarn = now
        end
        
        -- Return negative backoff to skip next polls
        -- This is handled by setting the backoff value
        Poller.backoffUntil = os.clock() + backoff
    end
end

-- Expose backoff state
Poller.backoffUntil = 0

-- Expose fail count for status overlay
function Poller.getFailCount()
    return failCount
end

function Poller.shouldPoll()
    return os.clock() >= Poller.backoffUntil
end

return Poller
