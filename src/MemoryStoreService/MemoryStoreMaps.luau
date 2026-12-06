--!strict
--!optimize 2
-- xonae

local MemoryStoreMaps = {}

-- dependencies
local MemoryStoreLimits = require(script.Parent.MemoryStoreLimits)
local checkCallback = require(script.Parent.Parent.Util.checkCallback)
local checkSelf = require(script.Parent.Parent.Util.checkSelf)
local createPagesAsync = require(script.Parent.Parent.Util.createPagesAsync)
local getTypeName = require(script.Parent.Parent.Util.getTypeName)
local toText = require(script.Parent.Parent.Util.toText)

-- types
type SortKey = number | string

type Item = {
    Key: string,
    Value: string,
    SortKey: SortKey?,
    Expires: number,
    Size: number,
}

type MapData = {
    Items: {[string]: Item?},
    Count: number,
    Size: number,
    Limits: MemoryStoreLimits.Structure,
}

type Bound = {
    Key: string?,
    SortKey: SortKey?,
}

-- constants
local MAX_RANGE_COUNT = 200
local MAX_LIST_COUNT = 200
local MAX_ITEMS = 1_000_000
local MAX_SIZE = 100 * 1024 * 1024
local CURSOR_PREFIX = "c:"

-- variables
local sortedMaps: {[string]: MapData?} = {}
local hashMaps: {[string]: MapData?} = {}

-- functions

--[[
    Returns the shared data for `name` in `maps`. `kind` is the structure type in errors.
]]
local function getData(maps: {[string]: MapData?}, name: string, kind: string): MapData
    local data = maps[name]
    if data ~= nil then
        return data
    end

    local newData: MapData = {
        Items = {},
        Count = 0,
        Size = 0,
        Limits = MemoryStoreLimits.CreateStructure(name, kind),
    }

    maps[name] = newData
    return newData
end

--[[
    Removes `key` from `data`. Frees the memory of the item.
]]
local function removeItem(data: MapData, key: string)
    local item = data.Items[key]
    if item == nil then
        return
    end

    data.Items[key] = nil
    data.Count -= 1
    data.Size -= item.Size
    MemoryStoreLimits.UseMemory(-item.Size)
end

--[[
    Returns the live item for `key`, or nil if it does not exist or has expired.
]]
local function getItem(data: MapData, key: string): Item?
    local item = data.Items[key]
    if item == nil then
        return nil
    end

    if item.Expires <= os.clock() then
        removeItem(data, key)
        return nil
    end

    return item
end

--[[
    Removes every expired item in `data`.
]]
local function sweep(data: MapData)
    local now = os.clock()
    for key, item in data.Items do
        if item ~= nil and item.Expires <= now then
            removeItem(data, key)
        end
    end
end

--[[
    Saves `json` with `sortKey` as the value of `key` in `data`.
    Returns true if the key already had a value. `limited` applies the sorted map size limits.
]]
local function setItem(data: MapData, key: string, json: string, seconds: number, sortKey: SortKey?, limited: boolean): boolean
    local old = getItem(data, key)
    local size = #key + #json + (if sortKey == nil then 0 else #tostring(sortKey))
    local change = size - (if old == nil then 0 else old.Size)

    if limited and old == nil and data.Count >= MAX_ITEMS then
        MemoryStoreLimits.Reject("DataStructureItemsOverLimit", "Exceeds data structure level item count limit (1M).")
    end

    if limited and data.Size + change > MAX_SIZE then
        MemoryStoreLimits.Reject(
            "DataStructureMemoryOverLimit",
            "Exceeds data structure level memory size limit (100 MB)."
        )
    end

    MemoryStoreLimits.UseMemory(change)

    if old == nil then
        data.Count += 1
    end

    data.Size += change
    data.Items[key] = {
        Key = key,
        Value = json,
        SortKey = sortKey,
        Expires = os.clock() + seconds,
        Size = size,
    }

    return old ~= nil
end

--[[
    Returns the sort group of `sortKey`. Numbers come first, then strings, then no sort key.
]]
local function getGroup(sortKey: SortKey?): number
    if typeof(sortKey) == "number" then
        return 1
    elseif typeof(sortKey) == "string" then
        return 2
    end

    return 3
end

--[[
    Compares two positions in a sorted map. Returns -1, 0 or 1.
    A nil key in `b` matches every key in its sort group.
]]
local function compare(aSortKey: SortKey?, aKey: string, bSortKey: SortKey?, bKey: string?): number
    local aGroup = getGroup(aSortKey)
    local bGroup = getGroup(bSortKey)
    if aGroup ~= bGroup then
        return if aGroup < bGroup then -1 else 1
    end

    if aSortKey ~= nil and bSortKey ~= nil and aSortKey ~= bSortKey then
        return if (aSortKey :: any) < (bSortKey :: any) then -1 else 1
    end

    if bKey == nil or aKey == bKey then
        return 0
    end

    return if aKey < bKey then -1 else 1
end

--[[
    Converts a range bound argument to a Bound, or nil if it holds nothing.
    The bound ignores a key that is not a string. Live does the same.
]]
local function toBound(value: unknown): Bound?
    if value == nil then
        return nil
    end

    if typeof(value) ~= "table" then
        MemoryStoreLimits.Fail("InternalError", "Unknown Error.")
    end

    local bound = value :: {[string]: unknown}
    local key = if typeof(bound.key) == "string" then bound.key :: string else nil
    local sortKey = MemoryStoreLimits.CheckSortKey(bound.sortKey)
    if key == nil and sortKey == nil then
        return nil
    end

    return {
        Key = key,
        SortKey = sortKey,
    }
end

-- api

--[[
    Creates a mock MemoryStoreSortedMap for `name`.
]]
function MemoryStoreMaps.CreateSortedMap(name: string): MemoryStoreSortedMap
    local map = {}
    local data = getData(sortedMaps, name, "sorted map")

    function map.GetAsync(self: unknown, key: unknown): (any, SortKey?)
        checkSelf(self, map, "GetAsync")

        local keyName = toText(key, 1)
        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName})

        local item = getItem(data, keyName)
        if item == nil then
            return nil, nil
        end

        return MemoryStoreLimits.Decode(item.Value), item.SortKey
    end

    function map.SetAsync(self: unknown, key: unknown, value: unknown, expiration: unknown, sortKey: unknown): boolean
        checkSelf(self, map, "SetAsync")

        local keyName = toText(key, 1)
        if value == nil then
            error("Argument 2 missing or nil", 0)
        end

        local seconds = MemoryStoreLimits.CheckExpiration(expiration, 3)
        local newSortKey = MemoryStoreLimits.CheckSortKey(sortKey)
        local json = MemoryStoreLimits.Encode(value)

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName, Expiration = seconds, Json = json, SortKey = newSortKey})

        return setItem(data, keyName, json, seconds, newSortKey, true)
    end

    function map.UpdateAsync(self: unknown, key: unknown, transform: unknown, expiration: unknown): (any, SortKey?)
        checkSelf(self, map, "UpdateAsync")

        local keyName = toText(key, 1)
        local callback = checkCallback(transform, 2)
        local seconds = MemoryStoreLimits.CheckExpiration(expiration, 3)

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName, Expiration = seconds})

        local item = getItem(data, keyName)
        local oldValue = if item == nil then nil else MemoryStoreLimits.Decode(item.Value)
        local newValue, sortKey = MemoryStoreLimits.RunTransform(callback, oldValue, if item == nil then nil else item.SortKey)
        if newValue == nil then
            return nil, nil
        end

        local newSortKey = MemoryStoreLimits.CheckSortKey(sortKey)
        local json = MemoryStoreLimits.Encode(newValue)
        MemoryStoreLimits.Validate(data.Limits, {Json = json, SortKey = newSortKey})
        setItem(data, keyName, json, seconds, newSortKey, true)

        return MemoryStoreLimits.Decode(json), newSortKey
    end

    function map.RemoveAsync(self: unknown, key: unknown)
        checkSelf(self, map, "RemoveAsync")

        local keyName = toText(key, 1)
        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName})
        removeItem(data, keyName)
    end

    function map.GetSizeAsync(self: unknown): number
        checkSelf(self, map, "GetSizeAsync")

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {})
        sweep(data)

        return data.Count
    end

    function map.GetRangeAsync(
        self: unknown,
        direction: unknown,
        count: unknown,
        exclusiveLowerBound: unknown,
        exclusiveUpperBound: unknown
    ): {{key: string, value: any, sortKey: SortKey?}}
        checkSelf(self, map, "GetRangeAsync")

        if direction == nil then
            error("Argument 1 missing or nil", 0)
        end

        local sortDirection = if typeof(direction) == "number" then Enum.SortDirection:FromValue(direction) else direction
        if typeof(sortDirection) ~= "EnumItem" or sortDirection.EnumType ~= Enum.SortDirection then
            error(`Unable to cast {getTypeName(direction)} to SortDirection`, 0)
        end

        local amount = math.floor(MemoryStoreLimits.ToNumber(count, 2, "int"))
        local lower = toBound(exclusiveLowerBound)
        local upper = toBound(exclusiveUpperBound)

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
        MemoryStoreLimits.Validate(data.Limits, {})

        if amount < 1 or amount > MAX_RANGE_COUNT then
            MemoryStoreLimits.Reject("InvalidRequest", "Invalid value for max number of items to get.")
        end

        sweep(data)

        local list: {Item} = {}
        for _, item in data.Items do
            if item == nil then
                continue
            end

            local aboveLower = lower == nil or compare(item.SortKey, item.Key, lower.SortKey, lower.Key) > 0
            local belowUpper = upper == nil or compare(item.SortKey, item.Key, upper.SortKey, upper.Key) < 0
            if aboveLower and belowUpper then
                table.insert(list, item)
            end
        end

        local descending = sortDirection == Enum.SortDirection.Descending
        table.sort(list, function(a, b)
            local order = compare(a.SortKey, a.Key, b.SortKey, b.Key)
            return if descending then order > 0 else order < 0
        end)

        local result = {}
        for i = 1, math.min(amount, #list) do
            local item = list[i]
            table.insert(result, {
                key = item.Key,
                value = MemoryStoreLimits.Decode(item.Value),
                sortKey = item.SortKey,
            })
        end

        MemoryStoreLimits.ChargeUnits(data.Limits, #result - 1)
        return result
    end

    map.Name = "Instance"
    map.ClassName = "MemoryStoreSortedMap"

    return (table.freeze(map) :: any) :: MemoryStoreSortedMap
end

--[[
    Creates a mock MemoryStoreHashMap for `name`.
]]
function MemoryStoreMaps.CreateHashMap(name: string): MemoryStoreHashMap
    local map = {}
    local data = getData(hashMaps, name, "hash map")

    function map.GetAsync(self: unknown, key: unknown): ...any
        checkSelf(self, map, "GetAsync")

        local keyName = toText(key, 1)
        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1, keyName, "Read")
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName})

        local item = getItem(data, keyName)
        if item == nil then
            return
        end

        return MemoryStoreLimits.Decode(item.Value)
    end

    function map.SetAsync(self: unknown, key: unknown, value: unknown, expiration: unknown): boolean
        checkSelf(self, map, "SetAsync")

        local keyName = toText(key, 1)
        if value == nil then
            error("Argument 2 missing or nil", 0)
        end

        local seconds = MemoryStoreLimits.CheckExpiration(expiration, 3)
        local json = MemoryStoreLimits.Encode(value)

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1, keyName, "Write")
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName, Expiration = seconds, Json = json})

        return setItem(data, keyName, json, seconds, nil, false)
    end

    function map.UpdateAsync(self: unknown, key: unknown, transform: unknown, expiration: unknown): ...any
        checkSelf(self, map, "UpdateAsync")

        local keyName = toText(key, 1)
        local callback = checkCallback(transform, 2)
        local seconds = MemoryStoreLimits.CheckExpiration(expiration, 3)

        MemoryStoreLimits.UseUnitsAsync(data.Limits, 2, keyName)
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName, Expiration = seconds})

        local item = getItem(data, keyName)
        local newValue = MemoryStoreLimits.RunTransform(callback, if item == nil then nil else MemoryStoreLimits.Decode(item.Value))
        if newValue == nil then
            return
        end

        local json = MemoryStoreLimits.Encode(newValue)
        MemoryStoreLimits.Validate(data.Limits, {Json = json})
        setItem(data, keyName, json, seconds, nil, false)

        return MemoryStoreLimits.Decode(json)
    end

    function map.RemoveAsync(self: unknown, key: unknown)
        checkSelf(self, map, "RemoveAsync")

        local keyName = toText(key, 1)
        MemoryStoreLimits.UseUnitsAsync(data.Limits, 1, keyName, "Write")
        MemoryStoreLimits.Validate(data.Limits, {Key = keyName})
        removeItem(data, keyName)
    end

    function map.ListItemsAsync(self: unknown, count: unknown): createPagesAsync.Pages
        checkSelf(self, map, "ListItemsAsync")

        local amount = math.floor(MemoryStoreLimits.ToNumber(count, 1, "int"))

        -- live reports a count below one with the expiration error
        if amount < 1 then
            MemoryStoreLimits.Fail(
                "InvalidExpirationTime",
                "The field 'expiration' time must be between 0 and 3,888,000."
            )
        end

        local function fetchAsync(cursor: string?): ({any}, string?)
            MemoryStoreLimits.UseUnitsAsync(data.Limits, 1)
            MemoryStoreLimits.Validate(data.Limits, {})

            if amount > MAX_LIST_COUNT then
                MemoryStoreLimits.Reject("InvalidParameter", `The field count must be between 1 and {MAX_LIST_COUNT}.`)
            end

            sweep(data)

            local after = if cursor == nil then nil else string.sub(cursor, #CURSOR_PREFIX + 1)
            local keys: {string} = {}
            for key in data.Items do
                if after == nil or key > after then
                    table.insert(keys, key)
                end
            end

            table.sort(keys)

            local items = {}
            for i = 1, math.min(amount, #keys) do
                local item = data.Items[keys[i]] :: Item
                table.insert(items, {key = item.Key, value = MemoryStoreLimits.Decode(item.Value)})
            end

            MemoryStoreLimits.ChargeUnits(data.Limits, #items)

            local last = items[#items]
            local nextCursor = if #keys > #items and last ~= nil then CURSOR_PREFIX .. last.key else nil
            return items, nextCursor
        end

        return createPagesAsync(fetchAsync, nil, false)
    end

    map.Name = "Instance"
    map.ClassName = "MemoryStoreHashMap"

    return (table.freeze(map) :: any) :: MemoryStoreHashMap
end

-- init
MemoryStoreLimits.AddSweeper(function()
    for _, data in sortedMaps do
        if data ~= nil then
            sweep(data)
        end
    end

    for _, data in hashMaps do
        if data ~= nil then
            sweep(data)
        end
    end
end)

-- export
return table.freeze(MemoryStoreMaps)