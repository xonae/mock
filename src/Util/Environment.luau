--!strict
--!optimize 2
-- xonae

local Environment = {}

-- services
local Players = game:GetService("Players")

-- dependencies
local Config = require(script.Parent.Parent.Config)

-- constants
local DEFAULT_CONCURRENT_USERS = 1_000_000
local DEFAULT_LIFETIME_USERS = 1_000_000
local DEFAULT_SERVER_COUNT = 64_000

-- variables
local random = Random.new()

-- api

--[[
    Returns the number of users in the experience at this time.
]]
function Environment.GetConcurrentUsers(): number
    return Config.ConcurrentUsers or DEFAULT_CONCURRENT_USERS
end

--[[
    Returns the number of users that have ever joined the experience.
]]
function Environment.GetLifetimeUsers(): number
    return Config.LifetimeUsers or DEFAULT_LIFETIME_USERS
end

--[[
    Returns the number of users in this server.
]]
function Environment.GetServerUsers(): number
    return Config.ServerUsers or #Players:GetPlayers()
end

--[[
    Returns the number of servers in the experience.
]]
function Environment.GetServerCount(): number
    return Config.ServerCount or DEFAULT_SERVER_COUNT
end

--[[
    Yields for the time in `Config.Latency`.
    A number is a fixed time in seconds. A NumberRange gives a random time in that range.
    The default is one frame.
]]
function Environment.WaitAsync()
    local latency = Config.Latency
    if latency == nil then
        task.wait()
    elseif typeof(latency) == "number" then
        task.wait(latency)
    else
        task.wait(random:NextNumber(latency.Min, latency.Max))
    end
end

-- export
return table.freeze(Environment)