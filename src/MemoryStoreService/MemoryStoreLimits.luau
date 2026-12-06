--!strict
--!optimize 2
-- xonae

local MemoryStoreLimits = {}

-- services
local HttpService = game:GetService("HttpService")

-- dependencies
local Bucket = require(script.Parent.Parent.Util.Bucket)
local Environment = require(script.Parent.Parent.Util.Environment)
local checkCallback = require(script.Parent.Parent.Util.checkCallback)
local getTypeName = require(script.Parent.Parent.Util.getTypeName)
local isSerialisable = require(script.Parent.Parent.Util.isSerialisable)

-- types
type Callback = checkCallback.Callback

export type Structure = {
    Name: string,
    Kind: string,
    Units: Bucket.Bucket,
    Reads: {[string]: Bucket.Bucket?},
    Writes: {[string]: Bucket.Bucket?},
}

export type Request = {
    Key: string?,
    Expiration: number?,
    Json: string?,
    SortKey: (number | string)?,
}

-- constants
local MAX_NAME_LENGTH = 128
local MAX_KEY_LENGTH = 128
local MAX_SORT_KEY_LENGTH = 128
local MAX_VALUE_SIZE = 32 * 1024
local MAX_EXPIRATION = 3_888_000
local BASE_MEMORY = 64 * 1024
local MEMORY_PER_USER = 1.2 * 1024
local STRUCTURE_UNIT_LIMIT = 100_000
local KEY_READ_LIMIT = 15_000
local KEY_WRITE_LIMIT = 5_000

local SUPPORTED_TYPES: {[string]: boolean} = table.freeze({
    ["nil"] = true,
    boolean = true,
    number = true,
    string = true,
    table = true,
    buffer = true,
})

-- variables
local random = Random.new()
local memoryUsed = 0
local sweepers: {() -> ()} = {}

local experienceUnits = Bucket.new(function()
    return 1000 + 120 * Environment.GetConcurrentUsers()
end)

-- functions

--[[
    Returns `count` random lowercase hexadecimal characters.
]]
local function getHex(count: number): string
    local characters = table.create(count)
    for i = 1, count do
        characters[i] = string.format("%x", random:NextInteger(0, 15))
    end

    return table.concat(characters)
end

--[[
    Returns the per minute Bucket of `key` in `map`. Creates the Bucket if it does not exist.
]]
local function getKeyBucket(map: {[string]: Bucket.Bucket?}, key: string, limit: number): Bucket.Bucket
    local bucket = map[key] or Bucket.new(function()
        return limit
    end)

    map[key] = bucket
    return bucket
end

-- api

--[[
    Throws an error that the engine makes before it sends a request.
]]
function MemoryStoreLimits.Fail(code: string, message: string): never
    error(`{code}: {message}`, 0)
end

--[[
    Throws an error that the memory store backend returns. These errors end with a request id.
]]
function MemoryStoreLimits.Reject(code: string, message: string): never
    error(`{code}: {message} RequestId: 00-{getHex(32)}-{getHex(16)}-00`, 0)
end

--[[
    Creates the request limits for the data structure called `name`.
    `kind` is the name of the structure type in errors, for example "hash map".
]]
function MemoryStoreLimits.CreateStructure(name: string, kind: string): Structure
    return {
        Name = name,
        Kind = kind,
        Units = Bucket.new(function()
            return STRUCTURE_UNIT_LIMIT
        end),
        Reads = {},
        Writes = {},
    }
end

--[[
    Adds `sweep` to the functions that remove expired items when memory runs out.
]]
function MemoryStoreLimits.AddSweeper(sweep: () -> ())
    table.insert(sweepers, sweep)
end

--[[
    Takes `units` request units for `structure`, then yields for the latency.
    `key` with `access` also uses the per key limit of a hash map.
    Throws if the experience, the data structure, or the key is over its limit.
]]
function MemoryStoreLimits.UseUnitsAsync(structure: Structure, units: number, key: string?, access: ("Read" | "Write")?)
    local keyBuckets: {Bucket.Bucket} = {}
    if key ~= nil then
        if access == "Read" or access == nil then
            table.insert(keyBuckets, getKeyBucket(structure.Reads, key, KEY_READ_LIMIT))
        end

        if access == "Write" or access == nil then
            table.insert(keyBuckets, getKeyBucket(structure.Writes, key, KEY_WRITE_LIMIT))
        end
    end

    local throttled = Bucket.Get(experienceUnits) < units or Bucket.Get(structure.Units) < units
    for _, bucket in keyBuckets do
        throttled = throttled or Bucket.Get(bucket) < units
    end

    if throttled then
        MemoryStoreLimits.Fail("RequestThrottled", "Recent MemoryStores requests hit one or more limits.")
    end

    Bucket.Take(experienceUnits, units)
    Bucket.Take(structure.Units, units)
    for _, bucket in keyBuckets do
        Bucket.Take(bucket, units)
    end

    Environment.WaitAsync()
end

--[[
    Takes `units` more request units for `structure` after a request finishes.
    
    The request already happened, so this never throws. A Bucket stops at zero.
]]
function MemoryStoreLimits.ChargeUnits(structure: Structure, units: number)
    Bucket.Take(experienceUnits, math.min(units, Bucket.Get(experienceUnits)))
    Bucket.Take(structure.Units, math.min(units, Bucket.Get(structure.Units)))
end

--[[
    Throws the backend error for the first part of `request` that is not valid.
    The check starts with the name of `structure`.
]]
function MemoryStoreLimits.Validate(structure: Structure, request: Request)
    if structure.Name == "" then
        MemoryStoreLimits.Reject("InvalidParameter", "The name field is required.")
    end

    if #structure.Name > MAX_NAME_LENGTH then
        MemoryStoreLimits.Reject("InvalidParameter", `The provided {structure.Kind} name is not valid.`)
    end

    local key = request.Key
    if key == "" then
        MemoryStoreLimits.Reject("InvalidParameter", "The key field is required.")
    end

    if key ~= nil and #key > MAX_KEY_LENGTH then
        MemoryStoreLimits.Reject("InvalidParameter", "The provided key is not valid.")
    end

    local expiration = request.Expiration
    if expiration ~= nil and expiration < 0 then
        MemoryStoreLimits.Reject("InvalidParameter", "The field expires must be between 0 and 3888000000.")
    end

    local json = request.Json
    if json ~= nil and #json > MAX_VALUE_SIZE then
        MemoryStoreLimits.Reject("ItemValueSizeTooLarge", "The item value size is too large.")
    end

    local sortKey = request.SortKey
    if typeof(sortKey) == "string" and #sortKey > MAX_SORT_KEY_LENGTH then
        MemoryStoreLimits.Reject("InvalidParameter", "The provided parameter is not valid.")
    end
end

--[[
    Changes the memory use of the experience by `bytes`.
    Throws if the new use goes over the memory quota. Removes expired items before it throws.
]]
function MemoryStoreLimits.UseMemory(bytes: number)
    local quota = BASE_MEMORY + MEMORY_PER_USER * Environment.GetConcurrentUsers()
    if bytes > 0 and memoryUsed + bytes > quota then
        for _, sweep in sweepers do
            sweep()
        end

        if memoryUsed + bytes > quota then
            MemoryStoreLimits.Reject("TotalMemoryOverLimit", "Exceeds universe-level memory quota.")
        end
    end

    memoryUsed += bytes
end

--[[
    Converts argument `index` to a number, as the engine does for number arguments.
    `typeName` is the engine type in the cast error, for example "int64".
]]
function MemoryStoreLimits.ToNumber(value: unknown, index: number, typeName: string): number
    if value == nil then
        error(`Argument {index} missing or nil`, 0)
    end

    local number = tonumber(value)
    if number == nil then
        error(`Unable to cast {getTypeName(value)} to {typeName}`, 0)
    end

    return number
end

--[[
    Converts argument `index` to an expiration time in seconds.
    Throws if the time is too long. The backend rejects a negative time later.
]]
function MemoryStoreLimits.CheckExpiration(expiration: unknown, index: number): number
    local seconds = MemoryStoreLimits.ToNumber(expiration, index, "int64")
    if seconds > MAX_EXPIRATION then
        MemoryStoreLimits.Fail(
            "InvalidExpirationTime",
            "The field 'expiration' time must be between 0 and 3,888,000."
        )
    end

    return seconds
end

--[[
    Converts `sortKey` to the number or string that a sorted map saves.
    As live, an empty string means no sort key. Booleans become 1 or 0. NaN becomes 0.
    Other types throw.
]]
function MemoryStoreLimits.CheckSortKey(sortKey: unknown): (number | string)?
    if sortKey == nil or sortKey == "" then
        return nil
    end

    if typeof(sortKey) == "string" then
        return sortKey
    end

    if typeof(sortKey) == "boolean" then
        return if sortKey then 1 else 0
    end

    if typeof(sortKey) == "number" then
        return if sortKey ~= sortKey then 0 else sortKey
    end

    return MemoryStoreLimits.Fail("InvalidRequest", "Unable to convert sortKey to a valid number or string.")
end

--[[
    Encodes `value` as JSON. Throws if memory stores can not save the value.
]]
function MemoryStoreLimits.Encode(value: unknown): string
    if not isSerialisable(value, SUPPORTED_TYPES) then
        MemoryStoreLimits.Fail("InvalidRequest", "Unable to convert value to json.")
    end

    local success, result = pcall(HttpService.JSONEncode, HttpService, value)
    if not success then
        error(result, 0)
    end

    return result
end

--[[
    Decodes a value that `MemoryStoreLimits.Encode` returned.
]]
function MemoryStoreLimits.Decode(json: string): any
    return HttpService:JSONDecode(json)
end

--[[
    Calls a transform function. Returns its first two results.
    The function may yield. Throws the live error if the function throws.
]]
function MemoryStoreLimits.RunTransform(callback: Callback, ...: any): (any, any)
    local results = table.pack(pcall(callback, ...))
    if not results[1] then
        MemoryStoreLimits.Fail("TransformCallbackFailed", "Failed to invoke transformation function.")
    end

    return results[2], results[3]
end

--[[
    Returns a new queue read id. Live ids are 32 lowercase hexadecimal characters.
]]
function MemoryStoreLimits.CreateReadId(): string
    return getHex(32)
end

-- export
return table.freeze(MemoryStoreLimits)