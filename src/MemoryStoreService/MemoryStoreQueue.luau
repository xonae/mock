--!strict
--!optimize 2
-- xonae

local MemoryStoreQueue = {}

-- dependencies
local MemoryStoreLimits = require(script.Parent.MemoryStoreLimits)
local checkSelf = require(script.Parent.Parent.Util.checkSelf)
local toText = require(script.Parent.Parent.Util.toText)

-- types
type Item = {
    Value: string,
    Priority: number,
    Order: number,
    Expires: number,
    Hidden: number,
    ReadId: string?,
    Size: number,
}

type QueueData = {
    Items: {Item},
    Order: number,
    Size: number,
    Limits: MemoryStoreLimits.Structure,
}

-- constants
local MAX_READ_COUNT = 100
local MAX_ITEMS = 1_000_000
local MAX_SIZE = 100 * 1024 * 1024
local POLL_TIME = 2

-- variables
local queues: {[string]: QueueData?} = {}

-- functions

--[[
    Removes the item at `index` in `data`. Frees the memory of the item.
]]
local function removeAt(data: QueueData, index: number)
    local item = table.remove(data.Items, index) :: Item
    data.Size -= item.Size
    MemoryStoreLimits.UseMemory(-item.Size)
end

--[[
    Removes every expired item in `data`.
]]
local function sweep(data: QueueData)
    local now = os.clock()
    for i = #data.Items, 1, -1 do
        if data.Items[i].Expires <= now then
            removeAt(data, i)
        end
    end
end

--[[
    Returns the shared data of the queue called `name`.
]]
local function getData(name: string): QueueData
    local data = queues[name]
    if data ~= nil then
        return data
    end

    local newData: QueueData = {
        Items = {},
        Order = 0,
        Size = 0,
        Limits = MemoryStoreLimits.CreateStructure(name, "queue"),
    }

    queues[name] = newData
    return newData
end

--[[
    Returns true if `a` comes before `b`. Higher priority comes first, then older items.
]]
local function isBefore(a: Item, b: Item): boolean
    if a.Priority ~= b.Priority then
        return a.Priority > b.Priority
    end

    return a.Order < b.Order
end

-- api

--[[
    Creates a mock MemoryStoreQueue for `name`. Reads hide items for `invisibilityTimeout` seconds.
]]
function MemoryStoreQueue.new(name: string, invisibilityTimeout: number): MemoryStoreQueue
    local queue = {}
    local data = getData(name)

    function queue.AddAsync(self: unknown, value: unknown, expiration: unknown, priority: unknown)
        checkSelf(self, queue, "AddAsync")

        if value == nil then
            error("Argument 1 missing or nil", 0)
        end

        local seconds = MemoryStoreLimits.CheckExpiration(expiration, 2)
        local itemPriority = if priority == nil then 0 else MemoryStoreLimits.ToNumber(priority, 3, "double")
        local json = MemoryStoreLimits.Encode(value)

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {Expiration = seconds, Json = json})
        sweep(data)

        if #data.Items >= MAX_ITEMS then
            MemoryStoreLimits.Reject("DataStructureItemsOverLimit", "Exceeds data structure level item count limit (1M).")
        end

        if data.Size + #json > MAX_SIZE then
            MemoryStoreLimits.Reject(
                "DataStructureMemoryOverLimit",
                "Exceeds data structure level memory size limit (100 MB)."
            )
        end

        MemoryStoreLimits.UseMemory(#json)

        data.Order += 1
        data.Size += #json

        local item: Item = {
            Value = json,
            Priority = itemPriority,
            Order = data.Order,
            Expires = os.clock() + seconds,
            Hidden = 0,
            ReadId = nil,
            Size = #json,
        }

        local index = #data.Items + 1
        for i, other in data.Items do
            if isBefore(item, other) then
                index = i
                break
            end
        end

        table.insert(data.Items, index, item)
    end

    function queue.ReadAsync(self: unknown, count: unknown, allOrNothing: unknown, waitTimeout: unknown): ...any
        checkSelf(self, queue, "ReadAsync")

        local amount = math.floor(MemoryStoreLimits.ToNumber(count, 1, "int"))
        local timeout = if waitTimeout == nil then -1 else MemoryStoreLimits.ToNumber(waitTimeout, 3, "double")
        local needAll = allOrNothing == true
        local started = os.clock()

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {})

        if amount < 1 or amount > MAX_READ_COUNT then
            MemoryStoreLimits.Reject("InvalidParameter", `The field count must be between 1 and {MAX_READ_COUNT}.`)
        end

        while true do
            sweep(data)

            local now = os.clock()
            local found: {Item} = {}
            for _, item in data.Items do
                if item.Hidden > now then
                    continue
                end

                table.insert(found, item)
                if #found == amount then
                    break
                end
            end

            if #found == amount or (#found > 0 and not needAll) then
                local readId = MemoryStoreLimits.CreateReadId()
                local values = {}

                for _, item in found do
                    item.Hidden = now + invisibilityTimeout
                    item.ReadId = readId
                    table.insert(values, MemoryStoreLimits.Decode(item.Value))
                end

                MemoryStoreLimits.ChargeUnits(data.Limits, #found - 1)
                return values, readId
            end

            local waited = os.clock() - started
            if timeout >= 0 and waited >= timeout then
                return
            end

            task.wait(if timeout >= 0 then math.min(POLL_TIME, timeout - waited) else POLL_TIME)
            MemoryStoreLimits.ChargeUnits(data.Limits, 1)
        end
    end

    function queue.RemoveAsync(self: unknown, id: unknown)
        checkSelf(self, queue, "RemoveAsync")

        local readId = toText(id, 1)
        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {})

        if readId == "" then
            MemoryStoreLimits.Reject("InvalidParameter", "The id field is required.")
        end

        local now = os.clock()
        for i = #data.Items, 1, -1 do
            local item = data.Items[i]
            if item.ReadId == readId and item.Hidden > now then
                removeAt(data, i)
            end
        end
    end

    function queue.GetSizeAsync(self: unknown, excludeInvisible: unknown): number
        checkSelf(self, queue, "GetSizeAsync")

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {})
        sweep(data)

        if excludeInvisible ~= true then
            return #data.Items
        end

        local now = os.clock()
        local size = 0
        for _, item in data.Items do
            if item.Hidden <= now then
                size += 1
            end
        end

        return size
    end

    queue.Name = "Instance"
    queue.ClassName = "MemoryStoreQueue"

    return (table.freeze(queue) :: any) :: MemoryStoreQueue
end

-- init
MemoryStoreLimits.AddSweeper(function()
    for _, data in queues do
        if data ~= nil then
            sweep(data)
        end
    end
end)

-- export
return table.freeze(MemoryStoreQueue)