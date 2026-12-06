--!strict
--!optimize 2
-- xonae

local DataStoreRequests = {}

-- dependencies
local Bucket = require(script.Parent.Parent.Util.Bucket)
local Environment = require(script.Parent.Parent.Util.Environment)

-- types
export type Context = {
    Api: string,
    Store: string,
}

export type Queue = "Get" | "Set" | "OrderedGet" | "OrderedSet"

export type Request = {
    Types: {string},
    Amount: number?,
    Queue: Queue?,
    Key: string?,
    Target: string?,
    Read: number?,
    Write: number?,
}

type Limit = {
    Base: number,
    PerPlayer: number,
}

type Usage = {
    Time: number,
    Amount: number,
}

-- constants
local MAX_QUEUE_SIZE = 30
local KEY_READ_LIMIT = 25 * 1024
local KEY_WRITE_LIMIT = 4 * 1024
local BASE_STORAGE = 500 * 1024 * 1024
local STORAGE_PER_USER = 1024 * 1024
local QUEUE_WARNING =
    "DataStore request was added to queue. If request queue fills, further requests will be dropped. Try sending fewer requests.Key = "

local DEFAULT_LIMITS: {[string]: Limit} = table.freeze({
    GetAsync = {Base = 60, PerPlayer = 40},
    SetIncrementAsync = {Base = 60, PerPlayer = 40},
    GetSortedAsync = {Base = 5, PerPlayer = 2},
    SetIncrementSortedAsync = {Base = 30, PerPlayer = 5},
    OnUpdate = {Base = 30, PerPlayer = 5},
    ListAsync = {Base = 5, PerPlayer = 2},
    GetVersionAsync = {Base = 5, PerPlayer = 2},
    RemoveVersionAsync = {Base = 5, PerPlayer = 2},
    StandardRead = {Base = 60, PerPlayer = 40},
    StandardWrite = {Base = 60, PerPlayer = 40},
    StandardList = {Base = 5, PerPlayer = 2},
    StandardRemove = {Base = 60, PerPlayer = 40},
    OrderedRead = {Base = 60, PerPlayer = 40},
    OrderedWrite = {Base = 30, PerPlayer = 5},
    OrderedList = {Base = 5, PerPlayer = 2},
    OrderedRemove = {Base = 30, PerPlayer = 5},
})

local MAX_LIMITS: {[string]: Limit} = table.freeze({
    GetAsync = {Base = 60, PerPlayer = 40},
    SetIncrementAsync = {Base = 60, PerPlayer = 40},
    GetSortedAsync = {Base = 5, PerPlayer = 2},
    SetIncrementSortedAsync = {Base = 30, PerPlayer = 5},
    ListAsync = {Base = 5, PerPlayer = 2},
    GetVersionAsync = {Base = 5, PerPlayer = 2},
    RemoveVersionAsync = {Base = 5, PerPlayer = 2},
    StandardRead = {Base = 10000, PerPlayer = 200},
    StandardWrite = {Base = 10000, PerPlayer = 200},
    StandardList = {Base = 10000, PerPlayer = 200},
    StandardRemove = {Base = 10000, PerPlayer = 200},
    OrderedRead = {Base = 10000, PerPlayer = 200},
    OrderedWrite = {Base = 10000, PerPlayer = 200},
    OrderedList = {Base = 10000, PerPlayer = 200},
    OrderedRemove = {Base = 10000, PerPlayer = 200},
})

local EXPERIENCE_LIMITS: {[string]: Limit} = table.freeze({
    StandardRead = {Base = 300, PerPlayer = 40},
    StandardWrite = {Base = 300, PerPlayer = 20},
    StandardList = {Base = 300, PerPlayer = 2},
    StandardRemove = {Base = 300, PerPlayer = 40},
    OrderedRead = {Base = 300, PerPlayer = 40},
    OrderedWrite = {Base = 300, PerPlayer = 20},
    OrderedList = {Base = 300, PerPlayer = 2},
    OrderedRemove = {Base = 300, PerPlayer = 40},
})

local DROP_CODES: {[string]: number} = table.freeze({
    GetAsync = 301,
    SetAsync = 302,
    IncrementAsync = 303,
    UpdateAsync = 304,
    GetSortedAsync = 305,
    RemoveAsync = 306,
})

local DROP_NAMES: {[string]: string} = table.freeze({
    GetAsync = "GetAsyncThrottle",
    SetAsync = "SetAsyncThrottle",
    IncrementAsync = "IncreAsyncThrottle",
    UpdateAsync = "UpdateAsyncThrottle",
    GetSortedAsync = "GetSortedThrottle",
    RemoveAsync = "RemoveAsyncThrottle",
})

-- variables
local overrides: {[string]: Limit?} = {}
local serverBuckets: {[string]: Bucket.Bucket} = {}
local experienceBuckets: {[string]: Bucket.Bucket?} = {}
local reads: {[string]: {Usage}?} = {}
local writes: {[string]: {Usage}?} = {}
local storageUsed = 0

local queues: {[string]: {thread}} = {
    Get = {},
    Set = {},
    OrderedGet = {},
    OrderedSet = {},
}

-- functions

--[[
    Returns true if every server Bucket in `request` holds at least `amount` tokens.
]]
local function hasTokens(request: Request, amount: number): boolean
    for _, requestType in request.Types do
        if Bucket.Get(serverBuckets[requestType]) < amount then
            return false
        end
    end

    return true
end

--[[
    Removes `amount` tokens from each server and experience Bucket in `request`.
]]
local function takeTokens(request: Request, amount: number)
    for _, requestType in request.Types do
        Bucket.Take(serverBuckets[requestType], amount)

        local experienceBucket = experienceBuckets[requestType]
        if experienceBucket ~= nil then
            Bucket.Take(experienceBucket, amount)
        end
    end
end

--[[
    Returns the kilobytes in `list` from the last minute. Removes older usage from `list`.
]]
local function getUsage(list: {Usage}, now: number): number
    while list[1] ~= nil and now - list[1].Time >= 60 do
        table.remove(list, 1)
    end

    local total = 0
    for _, usage in list do
        total += usage.Amount
    end

    return total
end

--[[
    Yields until `target` has room for `bytes` more in `map`, then records the usage.
    Each request counts as at least one kilobyte.
]]
local function useKeyLimit(map: {[string]: {Usage}?}, target: string, bytes: number?, limit: number)
    if bytes == nil then
        return
    end

    local list = map[target] or {}
    map[target] = list

    local amount = math.max(1, math.ceil(bytes / 1024))
    while getUsage(list, os.clock()) + amount > limit do
        task.wait()
    end

    table.insert(list, {Time = os.clock(), Amount = amount})
end

--[[
    Throws the live error for a request that `context` can not queue.
]]
local function drop(context: Context): never
    local code = DROP_CODES[context.Api]
    if code == nil then
        return DataStoreRequests.Fail(
            context,
            `{context.Api}Throttle`,
            `{context.Api} request dropped. Request was throttled.`
        )
    end

    local name = if context.Api == "GetSortedAsync" then "GetSorted" else context.Api
    return DataStoreRequests.Fail(
        context,
        DROP_NAMES[context.Api],
        `{code}: {name} request dropped. Request was throttled but queue was full.`
    )
end

-- api

--[[
    Prints the live warning for an error. Then throws `message`.
    
    `warning` replaces the text in the warning. The default is `message` without its code.
]]
function DataStoreRequests.Fail(context: Context, name: string, message: string, warning: string?): never
    local text = warning or (string.gsub(message, "^%w+: ", ""))
    if string.sub(text, -1) ~= "." then
        text ..= "."
    end

    warn(`DataStoreService: {name}: {text} API: {context.Api}, Data Store: {context.Store}`)
    error(message, 0)
end

--[[
    Throws the live error for a request that the data store backend rejects.
]]
function DataStoreRequests.Reject(context: Context, name: string, code: number, reason: string): never
    return DataStoreRequests.Fail(
        context,
        name,
        `502: API Services rejected request with error. Error code: {code} Reason: {reason}`,
        reason
    )
end

--[[
    Takes the budget for `request`. Then yields for the latency.
    A throttled request waits in its queue. The mock drops it if it has no queue or the queue is full.
    A key that is over its throughput limit makes the request wait until the key has room.
]]
function DataStoreRequests.SendAsync(context: Context, request: Request)
    local amount = request.Amount or 1

    for _, requestType in request.Types do
        local experienceBucket = experienceBuckets[requestType]
        if experienceBucket ~= nil and Bucket.Get(experienceBucket) < amount then
            DataStoreRequests.Fail(
                context,
                `{requestType}ExperienceThrottled`,
                `{requestType}ExperienceThrottled: {requestType} request was throttled by experience limits.`,
                `{requestType} request was throttled by experience limits.`
            )
        end
    end

    local queueName = request.Queue
    if queueName == nil then
        if not hasTokens(request, amount) then
            drop(context)
        end
    else
        local queue = queues[queueName]
        if #queue > 0 or not hasTokens(request, amount) then
            if #queue >= MAX_QUEUE_SIZE then
                drop(context)
            end

            warn(`{QUEUE_WARNING}{request.Key or ""}`)

            local thread = coroutine.running()
            table.insert(queue, thread)

            while queue[1] ~= thread or not hasTokens(request, amount) do
                task.wait()
            end

            table.remove(queue, 1)
        end
    end

    takeTokens(request, amount)

    local target = request.Target
    if target ~= nil then
        useKeyLimit(reads, target, request.Read, KEY_READ_LIMIT)
        useKeyLimit(writes, target, request.Write, KEY_WRITE_LIMIT)
    end

    Environment.WaitAsync()
end

--[[
    Changes the stored size of the experience by `bytes`.

    Throws if the new size goes over the storage limit for the experience.
]]
function DataStoreRequests.UseStorage(context: Context, bytes: number)
    local limit = BASE_STORAGE + STORAGE_PER_USER * Environment.GetLifetimeUsers()
    if bytes > 0 and storageUsed + bytes > limit then
        DataStoreRequests.Reject(context, "StorageLimitExceeded", 0, "Storage limit exceeded.")
    end

    storageUsed += bytes
end

--[[
    Returns the number of requests of `requestType` that this server can make at this time.
]]
function DataStoreRequests.GetBudget(requestType: string): number
    if requestType == "UpdateAsync" then
        return math.min(DataStoreRequests.GetBudget("GetAsync"), DataStoreRequests.GetBudget("SetIncrementAsync"))
    end

    return math.floor(Bucket.Get(serverBuckets[requestType]))
end

--[[
    Sets the per minute limit of `requestType` to `base` plus `perPlayer` for each user in the server.
]]
function DataStoreRequests.SetRateLimit(requestType: string, base: number, perPlayer: number)
    local max = MAX_LIMITS[requestType]
    if max == nil then
        error(`SetRateLimitForRequestType: Does not apply to DataStoreRequestType.{requestType}.`, 0)
    end

    if base < 0 or base > max.Base then
        error(
            `SetRateLimitForRequestType: proposed base limit {base} for DataStoreRequestType.{requestType} is out of range [0, {max.Base}].`,
            0
        )
    end

    if perPlayer < 0 or perPlayer > max.PerPlayer then
        error(
            `SetRateLimitForRequestType: proposed per-player limit {perPlayer} for DataStoreRequestType.{requestType} is out of range [0, {max.PerPlayer}].`,
            0
        )
    end

    overrides[requestType] = table.freeze({
        Base = base,
        PerPlayer = perPlayer,
    })
end

-- init
for requestType in DEFAULT_LIMITS do
    serverBuckets[requestType] = Bucket.new(function()
        local limit = overrides[requestType] or DEFAULT_LIMITS[requestType]
        return limit.Base + limit.PerPlayer * Environment.GetServerUsers()
    end)
end

for requestType, limit in EXPERIENCE_LIMITS do
    experienceBuckets[requestType] = Bucket.new(function()
        return limit.Base + limit.PerPlayer * Environment.GetConcurrentUsers()
    end)
end

-- export
return table.freeze(DataStoreRequests)