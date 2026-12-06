--!strict
--!optimize 2
-- xonae

local DataStoreValues = {}

-- services
local HttpService = game:GetService("HttpService")

-- dependencies
local DataStoreRequests = require(script.Parent.DataStoreRequests)
local getTypeName = require(script.Parent.Parent.Util.getTypeName)
local isSerialisable = require(script.Parent.Parent.Util.isSerialisable)

-- types
type Context = DataStoreRequests.Context

-- constants
local MAX_KEY_LENGTH = 50
local MAX_VALUE_SIZE = 4_194_304
local MAX_USER_IDS = 4
local MAX_METADATA_SIZE = 300

local SUPPORTED_TYPES: {[string]: boolean} = table.freeze({
    ["nil"] = true,
    boolean = true,
    number = true,
    string = true,
    table = true,
    buffer = true,
    thread = true,
})

-- api

--[[
    Throws the live error if `options` is not nil and not an Instance of `className`.
]]
function DataStoreValues.CheckOptions(options: unknown, index: number, className: string): Instance?
    if options == nil then
        return nil
    end

    if typeof(options) ~= "Instance" then
        error("Unable to cast value to Object", 0)
    end

    if not options:IsA(className) then
        error(`Argument {index} is invalid: expected '{className}' instance type`, 0)
    end

    return options
end

--[[
    Throws the live error if `value` is not nil and not an Array.
]]
function DataStoreValues.CheckArray(value: unknown): {unknown}?
    if value == nil then
        return nil
    end

    if typeof(value) ~= "table" or getTypeName(value) ~= "Array" then
        error(`Unable to cast {getTypeName(value)} to Array`, 0)
    end

    return value :: {unknown}
end

--[[
    Converts `delta` to the integer that IncrementAsync adds. The default is 1.
    Numbers round half away from zero. Strings must hold a number.
]]
function DataStoreValues.ToDelta(delta: unknown): number
    if delta == nil then
        return 1
    end

    local number = if typeof(delta) == "string" then tonumber(delta) else delta
    if typeof(number) ~= "number" then
        error(`Unable to cast {getTypeName(delta)} to int`, 0)
    end

    local value = number :: number
    return if value >= 0 then math.floor(value + 0.5) else -math.floor(-value + 0.5)
end

--[[
    Throws the live error if `key` is not a valid key name.
    With `allScopes`, `key` must be in the "scope/key" format. The length check then uses only the key part.
]]
function DataStoreValues.CheckKey(context: Context, key: string, allScopes: boolean)
    if key == "" then
        DataStoreRequests.Fail(context, "KeyNameEmpty", "101: Key name can't be empty.")
    end

    local name = key
    if allScopes then
        local slash = string.find(key, "/", 1, true)
        if slash == nil then
            DataStoreRequests.Fail(context, "InvalidKeyFormat", "518: Invalid key format with allScopes = true.")
        end

        name = string.sub(key, (slash :: number) + 1)
    end

    if #name > MAX_KEY_LENGTH then
        DataStoreRequests.Fail(context, "KeyNameLimit", "102: Key name exceeds the 50 character limit.")
    end
end

--[[
    Encodes `value` as JSON. Throws the live error if a data store can not save it.
    `typeName` replaces the type in the error. UpdateAsync uses an empty name.
]]
function DataStoreValues.Encode(context: Context, value: unknown, typeName: string?): string
    if not isSerialisable(value, SUPPORTED_TYPES) then
        DataStoreRequests.Fail(
            context,
            "CantStoreValue",
            `104: Cannot store {typeName or getTypeName(value)} in data store. Data stores can only accept valid UTF-8 characters.`
        )
    end

    local success, result = pcall(HttpService.JSONEncode, HttpService, value)
    if not success then
        error(result, 0)
    end

    if #result >= MAX_VALUE_SIZE then
        DataStoreRequests.Fail(context, "ValueTooLarge", "105: Serialized value exceeds 4MB limit.")
    end

    return result
end

--[[
    Decodes a value that `DataStoreValues.Encode` returned.
]]
function DataStoreValues.Decode(json: string): any
    return HttpService:JSONDecode(json)
end

--[[
    Throws the live error if `value` can not be saved in an OrderedDataStore.
]]
function DataStoreValues.CheckOrdered(context: Context, value: unknown): number
    if typeof(value) ~= "number" or value ~= value or math.abs(value) == math.huge or math.floor(value) ~= value then
        DataStoreRequests.Fail(
            context,
            "ValueNotAllowed",
            `103: {getTypeName(value)} is not allowed in data stores.`
        )
    end

    return value :: number
end

--[[
    Returns a copy of `userIds`. Throws the live error if the list is not valid.
]]
function DataStoreValues.CheckUserIds(context: Context, userIds: unknown): {number}
    if userIds == nil then
        return {}
    end

    if typeof(userIds) ~= "table" or getTypeName(userIds) ~= "Array" then
        DataStoreRequests.Fail(context, "AttributeFormatError", "513: Attribute userId format is invalid")
    end

    local result: {number} = {}
    for _, id in userIds :: {unknown} do
        if typeof(id) ~= "number" then
            DataStoreRequests.Fail(context, "AttributeFormatError", "513: Attribute userId format is invalid")
        end

        table.insert(result, id :: number)
    end

    if #result > MAX_USER_IDS then
        DataStoreRequests.Fail(context, "UserIdLimitExceeded", `512: UserID size exceeds limit of {MAX_USER_IDS}`)
    end

    return result
end

--[[
    Encodes `metadata` as JSON. Throws the live error if it is not valid.
]]
function DataStoreValues.EncodeMetadata(context: Context, metadata: unknown): string
    if metadata == nil then
        return "[]"
    end

    if typeof(metadata) ~= "table" then
        DataStoreRequests.Fail(context, "AttributeFormatError", "513: Attribute metadata format is invalid")
    end

    local json = HttpService:JSONEncode(metadata)
    if #json > MAX_METADATA_SIZE then
        DataStoreRequests.Fail(
            context,
            "AttributeSizeTooLarge",
            `511: Metadata attribute size exceeds {MAX_METADATA_SIZE} bytes limit.`
        )
    end

    return json
end

-- export
return table.freeze(DataStoreValues)