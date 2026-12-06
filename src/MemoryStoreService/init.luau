--!strict
--!optimize 2
-- xonae

local MemoryStoreService = {}

-- dependencies
local MemoryStoreLimits = require(script.MemoryStoreLimits)
local MemoryStoreMaps = require(script.MemoryStoreMaps)
local MemoryStoreQueue = require(script.MemoryStoreQueue)
local checkSelf = require(script.Parent.Util.checkSelf)
local toText = require(script.Parent.Util.toText)

-- constants
local DEFAULT_INVISIBILITY_TIMEOUT = 30

-- variables
local queues: {[string]: MemoryStoreQueue?} = {}
local sortedMaps: {[string]: MemoryStoreSortedMap?} = {}
local hashMaps: {[string]: MemoryStoreHashMap?} = {}

-- api

--[[
    Returns the MemoryStoreQueue for `name`.
    Reads through this queue hide items for `invisibilityTimeout` seconds. The default is 30.
]]
function MemoryStoreService.GetQueue(self: unknown, name: unknown, invisibilityTimeout: unknown): MemoryStoreQueue
    checkSelf(self, MemoryStoreService, "GetQueue")

    local queueName = toText(name, 1)
    local timeout = if invisibilityTimeout == nil
        then DEFAULT_INVISIBILITY_TIMEOUT
        else MemoryStoreLimits.ToNumber(invisibilityTimeout, 2, "int")

    local id = `{queueName}/{timeout}`
    local queue = queues[id] or MemoryStoreQueue.new(queueName, timeout)
    queues[id] = queue

    return queue
end

--[[
    Returns the MemoryStoreSortedMap for `name`.
]]
function MemoryStoreService.GetSortedMap(self: unknown, name: unknown): MemoryStoreSortedMap
    checkSelf(self, MemoryStoreService, "GetSortedMap")

    local mapName = toText(name, 1)
    local map = sortedMaps[mapName] or MemoryStoreMaps.CreateSortedMap(mapName)
    sortedMaps[mapName] = map

    return map
end

--[[
    Returns the MemoryStoreHashMap for `name`.
]]
function MemoryStoreService.GetHashMap(self: unknown, name: unknown): MemoryStoreHashMap
    checkSelf(self, MemoryStoreService, "GetHashMap")

    local mapName = toText(name, 1)
    local map = hashMaps[mapName] or MemoryStoreMaps.CreateHashMap(mapName)
    hashMaps[mapName] = map

    return map
end

-- export
return (table.freeze(MemoryStoreService) :: any) :: MemoryStoreService