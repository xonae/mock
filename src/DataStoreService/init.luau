--!strict
--!optimize 2
-- xonae

local DataStoreService = {}

-- dependencies
local DataStoreRequests = require(script.DataStoreRequests)
local DataStores = require(script.DataStores)
local checkSelf = require(script.Parent.Util.checkSelf)
local createPagesAsync = require(script.Parent.Util.createPagesAsync)
local getTypeName = require(script.Parent.Util.getTypeName)
local toText = require(script.Parent.Util.toText)

-- constants
local MAX_NAME_LENGTH = 50
local GLOBAL_SCOPE = "u"

-- variables
local dataStores: {[string]: DataStore?} = {}
local orderedDataStores: {[string]: OrderedDataStore?} = {}
local globalDataStore: DataStore? = nil

-- functions

--[[
    Throws the live error if `name` is not a valid data store name.
]]
local function checkName(name: string)
    if name == "" then
        error("DataStore name can't be empty string", 0)
    end

    if #name > MAX_NAME_LENGTH then
        error("DataStore name is too long", 0)
    end
end

--[[
    Throws the live error if `scope` is not a valid data store scope.
]]
local function checkScope(scope: string)
    if scope == "" then
        error("DataStore scope can't be empty string", 0)
    end

    if #scope > MAX_NAME_LENGTH then
        error("DataStore scope is too long", 0)
    end
end

--[[
    Converts `value` to the name of a DataStoreRequestType, as the engine casts enum arguments.
]]
local function toRequestType(value: unknown): string
    if value == nil then
        error("Argument 1 missing or nil", 0)
    end

    local item: EnumItem? = nil
    if typeof(value) == "EnumItem" then
        if value.EnumType ~= Enum.DataStoreRequestType then
            error(`Unable to cast {tostring(value.EnumType)} to DataStoreRequestType`, 0)
        end

        item = value
    elseif typeof(value) == "number" then
        item = Enum.DataStoreRequestType:FromValue(value)
    elseif typeof(value) == "string" then
        item = Enum.DataStoreRequestType:FromName(value)
    end

    if item == nil then
        error(`Unable to cast {getTypeName(value)} to DataStoreRequestType`, 0)
    end

    return item.Name
end

-- api

--[[
    Returns the DataStore for `name` and `scope`. The default scope is "global".
    Calls with the same arguments return the same DataStore.
]]
function DataStoreService.GetDataStore(self: unknown, name: unknown, scope: unknown, options: unknown): DataStore
    checkSelf(self, DataStoreService, "GetDataStore")

    local storeName = toText(name, 1)
    local storeScope = if scope == nil then "global" else tostring(scope)
    local allScopes = false

    if options ~= nil then
        if typeof(options) ~= "Instance" then
            error("Unable to cast value to Object", 0)
        end

        if not options:IsA("DataStoreOptions") then
            error("510: Options instance not of type DataStoreOptions", 0)
        end

        allScopes = (options :: DataStoreOptions).AllScopes
    end

    checkName(storeName)

    if allScopes then
        if storeScope ~= "" then
            error("DataStore scope should be an empty string allScopes is set to true", 0)
        end
    else
        checkScope(storeScope)
    end

    local id = `{storeName}/{storeScope}/{allScopes}`
    local store = dataStores[id] or DataStores.CreateDataStore(storeName, storeScope, allScopes)
    dataStores[id] = store

    return store
end

--[[
    Returns the default DataStore. This DataStore uses the scope "u".
]]
function DataStoreService.GetGlobalDataStore(self: unknown): DataStore
    checkSelf(self, DataStoreService, "GetGlobalDataStore")

    local store = globalDataStore or DataStores.CreateDataStore("", GLOBAL_SCOPE, false)
    globalDataStore = store

    return store
end

--[[
    Returns the OrderedDataStore for `name` and `scope`. The default scope is "global".
]]
function DataStoreService.GetOrderedDataStore(self: unknown, name: unknown, scope: unknown): OrderedDataStore
    checkSelf(self, DataStoreService, "GetOrderedDataStore")

    local storeName = toText(name, 1)
    local storeScope = if scope == nil then "global" else tostring(scope)
    checkName(storeName)
    checkScope(storeScope)

    local id = `{storeName}/{storeScope}`
    local store = orderedDataStores[id] or DataStores.CreateOrderedDataStore(storeName, storeScope)
    orderedDataStores[id] = store

    return store
end

--[[
    Returns the number of requests of `requestType` that this server can make at this time.
]]
function DataStoreService.GetRequestBudgetForRequestType(self: unknown, requestType: unknown): number
    checkSelf(self, DataStoreService, "GetRequestBudgetForRequestType")
    return DataStoreRequests.GetBudget(toRequestType(requestType))
end

--[[
    Sets the per minute limit of `requestType` on this server.
    The limit is `baseLimit` plus `perPlayerLimit` for each user in the server.
]]
function DataStoreService.SetRateLimitForRequestType(
    self: unknown,
    requestType: unknown,
    baseLimit: unknown,
    perPlayerLimit: unknown
)
    checkSelf(self, DataStoreService, "SetRateLimitForRequestType")

    local typeName = toRequestType(requestType)
    if baseLimit == nil then
        error("Argument 2 missing or nil", 0)
    end

    if perPlayerLimit == nil then
        error("Argument 3 missing or nil", 0)
    end

    local base = tonumber(baseLimit)
    if base == nil then
        error(`Unable to cast {getTypeName(baseLimit)} to int`, 0)
    end

    local perPlayer = tonumber(perPlayerLimit)
    if perPlayer == nil then
        error(`Unable to cast {getTypeName(perPlayerLimit)} to int`, 0)
    end

    DataStoreRequests.SetRateLimit(typeName, math.floor(base), math.floor(perPlayer))
end

--[[
    Returns Pages of DataStoreInfo for each data store whose name starts with `prefix`.
]]
function DataStoreService.ListDataStoresAsync(
    self: unknown,
    prefix: unknown,
    pageSize: unknown,
    cursor: unknown
): createPagesAsync.Pages
    checkSelf(self, DataStoreService, "ListDataStoresAsync")

    return DataStores.ListDataStoresAsync(
        if prefix == nil then "" else tostring(prefix),
        pageSize,
        if cursor == nil then nil else tostring(cursor)
    )
end

-- export
return (table.freeze(DataStoreService) :: any) :: DataStoreService