--!strict
--!optimize 2
-- xonae

local DataStores = {}

-- dependencies
local DataStoreRequests = require(script.Parent.DataStoreRequests)
local DataStoreValues = require(script.Parent.DataStoreValues)
local checkCallback = require(script.Parent.Parent.Util.checkCallback)
local checkSelf = require(script.Parent.Parent.Util.checkSelf)
local createConnection = require(script.Parent.Parent.Util.createConnection)
local createPagesAsync = require(script.Parent.Parent.Util.createPagesAsync)
local getTypeName = require(script.Parent.Parent.Util.getTypeName)
local toText = require(script.Parent.Parent.Util.toText)

-- types
type Context = DataStoreRequests.Context
type Pages = createPagesAsync.Pages
type Callback = checkCallback.Callback
type Connection = createConnection.Connection

type Version = {
    Version: string,
    Created: number,
    Deleted: boolean,
    Data: string?,
    UserIds: {number},
    Metadata: string,
}

type Entry = {
    Created: number,
    Ticks: string,
    Sequence: number,
    Versions: {Version},
}

type StoreData = {
    Created: number,
    Entries: {[string]: Entry?},
}

type KeyInfo = {
    CreatedTime: number,
    UpdatedTime: number,
    Version: string,
    GetUserIds: (self: KeyInfo) -> {number},
    GetMetadata: (self: KeyInfo) -> {[string]: any},
}

type Cached = {
    Expires: number,
    Data: string,
    Entry: Entry,
    Version: Version,
}

type OrderedItem = {
    key: string,
    value: number,
}

type Listener = {
    Callback: Callback,
    Connection: Connection,
}

-- constants
local CACHE_TIME = 4
local HOUR = 3_600_000
local MAX_FUTURE_TIME = 600_000
local TICKS_OFFSET = 621_355_968_000_000_000
local VERSION_PATTERN = "^%x+%.%d+%.%x+%.%d+$"
local CURSOR_PREFIX = "c:"
local DEFAULT_STORE_PAGE_SIZE = 32
local DEFAULT_KEY_PAGE_SIZE = 50
local DEFAULT_VERSION_PAGE_SIZE = 1024
local MAX_SORTED_PAGE_SIZE = 100
local MAX_BATCH_KEYS = 100

local BATCH_UNSUPPORTED =
    '{"errorType":"BatchGetUnsupportedOperation","errorMessage":"BatchGetAsync is not supported.","callbackMessage":"BatchGetAsync is not supported."}'
local INVALID_TIMESTAMP = "Timestamp must be positive and not more than ten minutes in the future."

-- variables
local standardData: {[string]: StoreData?} = {}
local orderedData: {[string]: {[string]: number}?} = {}
local listeners: {[string]: {Listener}?} = {}

-- functions

--[[
    Returns the current Unix time in milliseconds.
]]
local function getTime(): number
    return DateTime.now().UnixTimestampMillis
end

--[[
    Converts Unix time `ms` to .NET ticks in hexadecimal, as live version names use them.
]]
local function toTicks(ms: number): string
    return string.format("%016X", ms * 10_000 + TICKS_OFFSET)
end

--[[
    Returns true if `value` is a finite whole number.
]]
local function isInteger(value: unknown): boolean
    return typeof(value) == "number" and math.abs(value) ~= math.huge and math.floor(value) == value
end

--[[
    Returns the latest Version of `entry`, or nil if the key does not exist or is removed.
]]
local function getLatest(entry: Entry?): Version?
    if entry == nil then
        return nil
    end

    local version = entry.Versions[#entry.Versions]
    if version == nil or version.Deleted then
        return nil
    end

    return version
end

--[[
    Returns the stored size of `version` in bytes.
]]
local function getSize(version: Version?): number
    if version == nil or version.Data == nil then
        return 0
    end

    return #version.Data
end

--[[
    Creates the DataStoreKeyInfo for `version` of `entry`.
]]
local function createKeyInfo(entry: Entry, version: Version): KeyInfo
    local userIds = version.UserIds
    local metadata = version.Metadata

    return table.freeze({
        CreatedTime = entry.Created,
        UpdatedTime = version.Created,
        Version = version.Version,

        GetUserIds = function()
            return table.clone(userIds)
        end,

        GetMetadata = function()
            return DataStoreValues.Decode(metadata)
        end,
    })
end

--[[
    Moves the sequence of `entry` forward. Returns the next version name.
]]
local function nextVersion(entry: Entry, time: number): string
    entry.Sequence += 1
    return `{entry.Ticks}.{string.format("%010d", entry.Sequence)}.{toTicks(time)}.01`
end

--[[
    Calls `callback` for each change to the key with `id`. Returns a Connection.
]]
local function connect(id: string, callback: Callback): Connection
    local listener: Listener
    listener = {
        Callback = callback,
        Connection = createConnection(function()
            local list = listeners[id]
            local index = if list == nil then nil else table.find(list, listener)
            if list == nil or index == nil then
                return
            end

            table.remove(list, index)
            if #list == 0 then
                listeners[id] = nil
            end
        end),
    }

    local list = listeners[id] or {}
    listeners[id] = list
    table.insert(list, listener)

    return listener.Connection
end

--[[
    Calls each listener on the key with `id`. `getArguments` makes new arguments for each call.
]]
local function fire(id: string, getArguments: () -> ...any)
    local list = listeners[id]
    if list == nil then
        return
    end

    for _, listener in table.clone(list) do
        if listener.Connection.Connected then
            task.spawn(listener.Callback, getArguments())
        end
    end
end

--[[
    Calls `callback` the way UpdateAsync calls its transform function.
    If the callback throws or yields, prints the error and returns nothing.
]]
local function runTransform(callback: Callback, ...: any): {any}?
    local thread = coroutine.create(callback)
    local results = table.pack(coroutine.resume(thread, ...))

    if coroutine.status(thread) ~= "dead" then
        coroutine.close(thread)
        task.spawn(error, "Callbacks cannot yield", 0)
        return nil
    end

    if not results[1] then
        task.spawn(error, results[2], 0)
        return nil
    end

    return {results[2], results[3], results[4]}
end

--[[
    Returns the text after the prefix of `cursor`, or nil if there is no cursor.
    Throws the live error if these Pages did not make `cursor`.
]]
local function readCursor(context: Context, cursor: string?): string?
    if cursor == nil or cursor == "" then
        return nil
    end

    if string.sub(cursor, 1, #CURSOR_PREFIX) ~= CURSOR_PREFIX then
        DataStoreRequests.Reject(context, "InvalidExclusiveStartKey", 32, "The provided exclusive start key is not valid.")
    end

    return string.sub(cursor, #CURSOR_PREFIX + 1)
end

--[[
    Returns one page of `list`. Also returns the cursor of the next page.
    The page starts at the first item where `isAfter` is true, or at the start if `isAfter` is nil.
]]
local function slice<T>(list: {T}, pageSize: number, isAfter: ((T) -> boolean)?, getId: (T) -> string): ({T}, string?)
    local first = 1
    if isAfter ~= nil then
        first = #list + 1

        for i, item in list do
            if isAfter(item) then
                first = i
                break
            end
        end
    end

    local last = math.min(#list, first + pageSize - 1)
    local items = table.move(list, first, last, 1, {})
    local cursor = if last < #list then CURSOR_PREFIX .. getId(list[last]) else nil

    return items, cursor
end

--[[
    Converts `pageSize` to a page size. Values of zero or less use `default`.
]]
local function toPageSize(pageSize: unknown, default: number): number
    local size = tonumber(pageSize) or 0
    return if size <= 0 then default else math.floor(size)
end

-- api

--[[
    Creates a mock DataStore for `name` and `scope`.
    With `allScopes`, keys use the "scope/key" format.
]]
function DataStores.CreateDataStore(name: string, scope: string, allScopes: boolean): DataStore
    local store = {}
    local cache: {[string]: Cached?} = {}
    local scopePrefix = if allScopes then "" else `{scope}/`

    local function getContext(api: string): Context
        return {Api = api, Store = name}
    end

    local function getEntry(fullKey: string): Entry?
        local data = standardData[name]
        return if data == nil then nil else data.Entries[fullKey]
    end

    local function getTarget(fullKey: string): string
        return `S{name}/{fullKey}`
    end

    local function remember(fullKey: string, entry: Entry, version: Version)
        local data = version.Data
        if data == nil then
            return
        end

        cache[fullKey] = {
            Expires = os.clock() + CACHE_TIME,
            Data = data,
            Entry = entry,
            Version = version,
        }
    end

    --[[
        Saves `json` as a new Version of `fullKey`. Returns the Entry and the Version.
        A write replaces the latest Version if both are in the same UTC hour.
    ]]
    local function commit(context: Context, fullKey: string, json: string, userIds: {number}, metadata: string): (Entry, Version)
        local time = getTime()
        local current = getEntry(fullKey)
        DataStoreRequests.UseStorage(context, #json - getSize(getLatest(current)))

        local data: StoreData = standardData[name] or {Created = time, Entries = {}}
        standardData[name] = data

        local entry: Entry = current or {Created = time, Ticks = toTicks(time), Sequence = 0, Versions = {}}
        data.Entries[fullKey] = entry

        local version: Version = {
            Version = nextVersion(entry, time),
            Created = time,
            Deleted = false,
            Data = json,
            UserIds = userIds,
            Metadata = metadata,
        }

        local last = entry.Versions[#entry.Versions]
        if last ~= nil and last.Created // HOUR == time // HOUR then
            entry.Versions[#entry.Versions] = version
        else
            table.insert(entry.Versions, version)
        end

        remember(fullKey, entry, version)
        fire(getTarget(fullKey), function()
            return DataStoreValues.Decode(json), createKeyInfo(entry, version)
        end)

        return entry, version
    end

    function store.GetAsync(self: unknown, key: unknown, options: unknown): ...any
        checkSelf(self, store, "GetAsync")

        local keyName = toText(key, 1)
        local getOptions = DataStoreValues.CheckOptions(options, 2, "DataStoreGetOptions")
        local context = getContext("GetAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        local fullKey = scopePrefix .. keyName
        local cached = cache[fullKey]
        local useCache = getOptions == nil or (getOptions :: DataStoreGetOptions).UseCache
        if useCache and cached ~= nil and cached.Expires > os.clock() then
            return DataStoreValues.Decode(cached.Data), createKeyInfo(cached.Entry, cached.Version)
        end

        DataStoreRequests.SendAsync(context, {
            Types = {"GetAsync", "StandardRead"},
            Queue = "Get",
            Key = keyName,
            Target = getTarget(fullKey),
            Read = getSize(getLatest(getEntry(fullKey))),
        })

        local entry = getEntry(fullKey)
        local version = getLatest(entry)
        if entry == nil or version == nil or version.Data == nil then
            return
        end

        remember(fullKey, entry, version)
        return DataStoreValues.Decode(version.Data), createKeyInfo(entry, version)
    end

    function store.SetAsync(self: unknown, key: unknown, value: unknown, userIds: unknown, options: unknown): string
        checkSelf(self, store, "SetAsync")

        local keyName = toText(key, 1)
        if value == nil then
            error("Argument 2 missing or nil", 0)
        end

        local idList = DataStoreValues.CheckArray(userIds)
        local setOptions = DataStoreValues.CheckOptions(options, 4, "DataStoreSetOptions")
        local context = getContext("SetAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        local json = DataStoreValues.Encode(context, value)
        local ids = DataStoreValues.CheckUserIds(context, idList)
        local metadata = DataStoreValues.EncodeMetadata(
            context,
            if setOptions == nil then nil else (setOptions :: DataStoreSetOptions):GetMetadata()
        )

        local fullKey = scopePrefix .. keyName
        DataStoreRequests.SendAsync(context, {
            Types = {"SetIncrementAsync", "StandardWrite"},
            Queue = "Set",
            Key = keyName,
            Target = getTarget(fullKey),
            Write = #json,
        })

        local _, version = commit(context, fullKey, json, ids, metadata)
        return version.Version
    end

    function store.UpdateAsync(self: unknown, key: unknown, transform: unknown): ...any
        checkSelf(self, store, "UpdateAsync")

        local keyName = toText(key, 1)
        local callback = checkCallback(transform, 2)
        local context = getContext("UpdateAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        local fullKey = scopePrefix .. keyName
        local size = getSize(getLatest(getEntry(fullKey)))
        DataStoreRequests.SendAsync(context, {
            Types = {"SetIncrementAsync", "StandardWrite"},
            Queue = "Set",
            Key = keyName,
            Target = getTarget(fullKey),
            Read = size,
            Write = size,
        })

        local entry = getEntry(fullKey)
        local latest = getLatest(entry)
        local oldValue = if latest ~= nil and latest.Data ~= nil then DataStoreValues.Decode(latest.Data) else nil
        local keyInfo = if entry ~= nil and latest ~= nil then createKeyInfo(entry, latest) else nil

        local results = runTransform(callback, oldValue, keyInfo)
        if results == nil then
            return
        end

        if results[1] == nil then
            return nil
        end

        local json = DataStoreValues.Encode(context, results[1], "")
        local ids = DataStoreValues.CheckUserIds(context, results[2])
        local metadata = DataStoreValues.EncodeMetadata(context, results[3])

        local newEntry, version = commit(context, fullKey, json, ids, metadata)
        return DataStoreValues.Decode(json), createKeyInfo(newEntry, version)
    end

    function store.IncrementAsync(self: unknown, key: unknown, delta: unknown, userIds: unknown, options: unknown): ...any
        checkSelf(self, store, "IncrementAsync")

        local keyName = toText(key, 1)
        local amount = DataStoreValues.ToDelta(delta)
        local idList = DataStoreValues.CheckArray(userIds)
        local incrementOptions = DataStoreValues.CheckOptions(options, 4, "DataStoreIncrementOptions")
        local context = getContext("IncrementAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        local ids = DataStoreValues.CheckUserIds(context, idList)
        local metadata = DataStoreValues.EncodeMetadata(
            context,
            if incrementOptions == nil then nil else (incrementOptions :: DataStoreIncrementOptions):GetMetadata()
        )

        local fullKey = scopePrefix .. keyName
        DataStoreRequests.SendAsync(context, {
            Types = {"SetIncrementAsync", "StandardWrite"},
            Queue = "Set",
            Key = keyName,
            Target = getTarget(fullKey),
            Write = 1,
        })

        local latest = getLatest(getEntry(fullKey))
        local oldValue = if latest ~= nil and latest.Data ~= nil then DataStoreValues.Decode(latest.Data) else 0
        if not isInteger(oldValue) then
            DataStoreRequests.Reject(context, "RequestRejected", 24, "Key value is not numeric.")
        end

        local newValue = oldValue + amount
        local entry, version = commit(context, fullKey, DataStoreValues.Encode(context, newValue), ids, metadata)
        return newValue, createKeyInfo(entry, version)
    end

    function store.RemoveAsync(self: unknown, key: unknown): ...any
        checkSelf(self, store, "RemoveAsync")

        local keyName = toText(key, 1)
        local context = getContext("RemoveAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        local fullKey = scopePrefix .. keyName
        DataStoreRequests.SendAsync(context, {
            Types = {"SetIncrementAsync", "StandardRemove"},
            Queue = "Set",
            Key = keyName,
            Target = getTarget(fullKey),
            Write = 0,
        })

        cache[fullKey] = nil

        local entry = getEntry(fullKey)
        local latest = getLatest(entry)
        if entry == nil or latest == nil or latest.Data == nil then
            return
        end

        DataStoreRequests.UseStorage(context, -#latest.Data)

        local time = getTime()
        table.insert(entry.Versions, {
            Version = nextVersion(entry, time),
            Created = time,
            Deleted = true,
            Data = nil,
            UserIds = {},
            Metadata = "[]",
        })

        fire(getTarget(fullKey), function()
            return nil, nil
        end)

        return DataStoreValues.Decode(latest.Data), createKeyInfo(entry, latest)
    end

    function store.BatchGetAsync(self: unknown): never
        checkSelf(self, store, "BatchGetAsync")
        error(BATCH_UNSUPPORTED, 0)
    end

    function store.OnUpdate(self: unknown, key: unknown, callback: unknown): Connection
        checkSelf(self, store, "OnUpdate")

        local keyName = toText(key, 1)
        local listener = checkCallback(callback, 2)
        DataStoreValues.CheckKey(getContext("OnUpdate"), keyName, allScopes)

        return connect(getTarget(scopePrefix .. keyName), listener)
    end

    function store.GetVersionAsync(self: unknown, key: unknown, version: unknown): ...any
        checkSelf(self, store, "GetVersionAsync")

        local keyName = toText(key, 1)
        local versionName = toText(version, 2)
        local context = getContext("GetVersionAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        local fullKey = scopePrefix .. keyName
        DataStoreRequests.SendAsync(context, {
            Types = {"GetVersionAsync", "StandardRead"},
            Target = getTarget(fullKey),
            Read = getSize(getLatest(getEntry(fullKey))),
        })

        local entry = getEntry(fullKey)
        if versionName == "" then
            local latest = getLatest(entry)
            if entry == nil or latest == nil or latest.Data == nil then
                return
            end

            return DataStoreValues.Decode(latest.Data), createKeyInfo(entry, latest)
        end

        if string.match(versionName, VERSION_PATTERN) == nil then
            DataStoreRequests.Reject(context, "RequestRejected", 25, "The provided version is not valid.")
        end

        if entry == nil then
            return
        end

        for _, v in entry.Versions do
            if v.Version ~= versionName then
                continue
            end

            if v.Deleted or v.Data == nil then
                return
            end

            return DataStoreValues.Decode(v.Data), createKeyInfo(entry, v)
        end

        return
    end

    function store.GetVersionAtTimeAsync(self: unknown, key: unknown, timestamp: unknown): ...any
        checkSelf(self, store, "GetVersionAtTimeAsync")

        local keyName = toText(key, 1)
        if timestamp == nil then
            error("Argument 2 missing or nil", 0)
        end

        local time = tonumber(timestamp)
        if time == nil then
            error(`Unable to cast {getTypeName(timestamp)} to int64`, 0)
        end

        local context = getContext("GetVersionAtTimeAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        if time <= 0 or time > getTime() + MAX_FUTURE_TIME then
            DataStoreRequests.Fail(context, "InvalidTimestamp", `InvalidTimestamp: {INVALID_TIMESTAMP}`, INVALID_TIMESTAMP)
        end

        local fullKey = scopePrefix .. keyName
        DataStoreRequests.SendAsync(context, {
            Types = {"GetVersionAsync", "StandardRead"},
            Target = getTarget(fullKey),
            Read = getSize(getLatest(getEntry(fullKey))),
        })

        local entry = getEntry(fullKey)
        if entry == nil then
            return
        end

        -- live compares against the timestamp rounded down to the second
        local limit = time // 1000 * 1000
        local found: Version? = nil
        for _, v in entry.Versions do
            if v.Created > limit then
                break
            end

            found = v
        end

        if found == nil or found.Deleted or found.Data == nil then
            return
        end

        return DataStoreValues.Decode(found.Data), createKeyInfo(entry, found)
    end

    function store.ListVersionsAsync(
        self: unknown,
        key: unknown,
        sortDirection: unknown,
        minDate: unknown,
        maxDate: unknown,
        pageSize: unknown
    ): Pages
        checkSelf(self, store, "ListVersionsAsync")

        local keyName = toText(key, 1)
        local context = getContext("ListVersionsAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        local fullKey = scopePrefix .. keyName
        local descending = sortDirection == Enum.SortDirection.Descending
        local minTime = tonumber(minDate) or 0
        local maxTime = tonumber(maxDate) or 0
        local size = toPageSize(pageSize, DEFAULT_VERSION_PAGE_SIZE)

        local function fetchAsync(cursor: string?): ({any}, string?)
            DataStoreRequests.SendAsync(context, {Types = {"ListAsync", "StandardList"}})

            local after = readCursor(context, cursor)
            local entry = getEntry(fullKey)
            if entry == nil then
                DataStoreRequests.Reject(context, "KeyNotFound", 11, "The requested key does not exist.")
            end

            local list: {Version} = {}
            for _, v in (entry :: Entry).Versions do
                if (minTime <= 0 or v.Created >= minTime) and (maxTime <= 0 or v.Created <= maxTime) then
                    table.insert(list, v)
                end
            end

            if descending then
                table.sort(list, function(a, b)
                    return a.Version > b.Version
                end)
            end

            local isAfter = if after == nil
                then nil
                else function(v: Version): boolean
                    return if descending then v.Version < after else v.Version > after
                end

            local versions, nextCursor = slice(list, size, isAfter, function(v: Version): string
                return v.Version
            end)

            -- live descending lists end with an extra empty page
            local last = versions[#versions]
            if descending and nextCursor == nil and last ~= nil then
                nextCursor = CURSOR_PREFIX .. last.Version
            end

            local items = {}
            for _, v in versions do
                table.insert(items, table.freeze({
                    Version = v.Version,
                    CreatedTime = v.Created,
                    IsDeleted = v.Deleted,
                }))
            end

            return items, nextCursor
        end

        return createPagesAsync(fetchAsync, nil, false)
    end

    function store.ListKeysAsync(
        self: unknown,
        prefix: unknown,
        pageSize: unknown,
        cursor: unknown,
        excludeDeleted: unknown
    ): Pages
        checkSelf(self, store, "ListKeysAsync")

        local context = getContext("ListKeysAsync")
        local keyPrefix = if prefix == nil then "" else tostring(prefix)
        local size = toPageSize(pageSize, DEFAULT_KEY_PAGE_SIZE)

        local function fetchAsync(pageCursor: string?): ({any}, string?)
            DataStoreRequests.SendAsync(context, {Types = {"ListAsync", "StandardList"}})

            local after = readCursor(context, pageCursor)
            local data = standardData[name]
            local names: {string} = {}

            if data ~= nil then
                for fullKey, entry in data.Entries do
                    if string.sub(fullKey, 1, #scopePrefix) ~= scopePrefix then
                        continue
                    end

                    local keyName = string.sub(fullKey, #scopePrefix + 1)
                    if string.sub(keyName, 1, #keyPrefix) ~= keyPrefix then
                        continue
                    end

                    if excludeDeleted == true and getLatest(entry) == nil then
                        continue
                    end

                    table.insert(names, keyName)
                end
            end

            table.sort(names)

            local isAfter = if after == nil
                then nil
                else function(keyName: string): boolean
                    return keyName > after
                end

            local page, nextCursor = slice(names, size, isAfter, function(keyName: string): string
                return keyName
            end)

            local items = {}
            for _, keyName in page do
                table.insert(items, table.freeze({KeyName = keyName}))
            end

            return items, nextCursor
        end

        return createPagesAsync(fetchAsync, if cursor == nil then nil else tostring(cursor), true)
    end

    function store.RemoveVersionAsync(self: unknown, key: unknown, version: unknown)
        checkSelf(self, store, "RemoveVersionAsync")

        local keyName = toText(key, 1)
        local versionName = toText(version, 2)
        local context = getContext("RemoveVersionAsync")
        DataStoreValues.CheckKey(context, keyName, allScopes)

        DataStoreRequests.SendAsync(context, {Types = {"RemoveVersionAsync"}})

        if string.match(versionName, VERSION_PATTERN) == nil then
            DataStoreRequests.Reject(context, "RequestRejected", 25, "The provided version is not valid.")
        end

        local fullKey = scopePrefix .. keyName
        local entry = getEntry(fullKey)
        if entry == nil then
            return
        end

        for _, v in entry.Versions do
            if v.Version ~= versionName or v.Deleted then
                continue
            end

            if v == getLatest(entry) then
                DataStoreRequests.UseStorage(context, -getSize(v))
                cache[fullKey] = nil
            end

            v.Deleted = true
            return
        end
    end

    store.Name = name
    store.ClassName = "DataStore"

    return (table.freeze(store) :: any) :: DataStore
end

--[[
    Creates a mock OrderedDataStore for `name` and `scope`.
]]
function DataStores.CreateOrderedDataStore(name: string, scope: string): OrderedDataStore
    local store = {}
    local cache: {[string]: {Expires: number, Value: number}?} = {}
    local scopePrefix = `{scope}/`

    local function getContext(api: string): Context
        return {Api = api, Store = name}
    end

    local function getValues(): {[string]: number}
        local values = orderedData[name] or {}
        orderedData[name] = values
        return values
    end

    local function getTarget(fullKey: string): string
        return `O{name}/{fullKey}`
    end

    local function setValue(fullKey: string, value: number)
        getValues()[fullKey] = value
        cache[fullKey] = {Expires = os.clock() + CACHE_TIME, Value = value}
        fire(getTarget(fullKey), function()
            return value
        end)
    end

    local function sendWriteAsync(context: Context, keyName: string, fullKey: string, requestType: string)
        DataStoreRequests.SendAsync(context, {
            Types = {"SetIncrementSortedAsync", requestType},
            Queue = "OrderedSet",
            Key = keyName,
            Target = getTarget(fullKey),
            Write = 1,
        })
    end

    function store.GetAsync(self: unknown, key: unknown): ...any
        checkSelf(self, store, "GetAsync")

        local keyName = toText(key, 1)
        local context = getContext("GetAsync")
        DataStoreValues.CheckKey(context, keyName, false)

        local fullKey = scopePrefix .. keyName
        local cached = cache[fullKey]
        if cached ~= nil and cached.Expires > os.clock() then
            return cached.Value
        end

        DataStoreRequests.SendAsync(context, {
            Types = {"OrderedRead"},
            Queue = "OrderedGet",
            Key = keyName,
            Target = getTarget(fullKey),
            Read = 1,
        })

        local value = getValues()[fullKey]
        if value == nil then
            return
        end

        cache[fullKey] = {Expires = os.clock() + CACHE_TIME, Value = value}
        return value
    end

    function store.SetAsync(self: unknown, key: unknown, value: unknown, userIds: unknown)
        checkSelf(self, store, "SetAsync")

        local keyName = toText(key, 1)
        if value == nil then
            error("Argument 2 missing or nil", 0)
        end

        local context = getContext("SetAsync")
        DataStoreValues.CheckKey(context, keyName, false)

        local number = DataStoreValues.CheckOrdered(context, value)
        if userIds ~= nil then
            DataStoreRequests.Fail(context, "ParameterNotAllowed", "517: Additional parameter UserIds not allowed")
        end

        local fullKey = scopePrefix .. keyName
        sendWriteAsync(context, keyName, fullKey, "OrderedWrite")
        setValue(fullKey, number)
    end

    function store.IncrementAsync(self: unknown, key: unknown, delta: unknown, userIds: unknown): number
        checkSelf(self, store, "IncrementAsync")

        local keyName = toText(key, 1)
        local amount = DataStoreValues.ToDelta(delta)
        local context = getContext("IncrementAsync")
        DataStoreValues.CheckKey(context, keyName, false)

        if userIds ~= nil then
            DataStoreRequests.Fail(context, "ParameterNotAllowed", "517: Additional parameter UserIds not allowed")
        end

        local fullKey = scopePrefix .. keyName
        sendWriteAsync(context, keyName, fullKey, "OrderedWrite")

        local newValue = (getValues()[fullKey] or 0) + amount
        setValue(fullKey, newValue)
        return newValue
    end

    function store.UpdateAsync(self: unknown, key: unknown, transform: unknown): ...any
        checkSelf(self, store, "UpdateAsync")

        local keyName = toText(key, 1)
        local callback = checkCallback(transform, 2)
        local context = getContext("UpdateAsync")
        DataStoreValues.CheckKey(context, keyName, false)

        local fullKey = scopePrefix .. keyName
        sendWriteAsync(context, keyName, fullKey, "OrderedWrite")

        local results = runTransform(callback, getValues()[fullKey])
        if results == nil then
            return
        end

        if results[1] == nil then
            return nil
        end

        local newValue = DataStoreValues.CheckOrdered(context, results[1])
        setValue(fullKey, newValue)
        return newValue
    end

    function store.RemoveAsync(self: unknown, key: unknown): ...any
        checkSelf(self, store, "RemoveAsync")

        local keyName = toText(key, 1)
        local context = getContext("RemoveAsync")
        DataStoreValues.CheckKey(context, keyName, false)

        local fullKey = scopePrefix .. keyName
        sendWriteAsync(context, keyName, fullKey, "OrderedRemove")

        local values = getValues()
        local oldValue = values[fullKey]
        cache[fullKey] = nil

        if oldValue == nil then
            return
        end

        values[fullKey] = nil
        fire(getTarget(fullKey), function()
            return nil
        end)

        return oldValue
    end

    function store.BatchGetAsync(self: unknown, keys: unknown): {[string]: {value: number}}
        checkSelf(self, store, "BatchGetAsync")

        if keys == nil then
            error("Argument 1 missing or nil", 0)
        end

        local list = DataStoreValues.CheckArray(keys) :: {unknown}
        local context = getContext("BatchGetAsync")

        if #list == 0 then
            DataStoreRequests.Fail(
                context,
                "BatchGetKeysTooFew",
                "OrderedDataStore BatchGetAsync keys array cannot be empty.",
                "BatchGetAsync keys array cannot be empty."
            )
        end

        if #list > MAX_BATCH_KEYS then
            DataStoreRequests.Fail(
                context,
                "BatchGetKeysTooMany",
                `OrderedDataStore BatchGetAsync exceeded the {MAX_BATCH_KEYS} key limit.`,
                `BatchGetAsync exceeded the {MAX_BATCH_KEYS} key limit.`
            )
        end

        for _, keyName in list do
            if typeof(keyName) ~= "string" then
                DataStoreRequests.Fail(
                    context,
                    "BatchGetInvalidKeyType",
                    "513: Attribute keys format is invalid",
                    "BatchGetAsync keys must be strings."
                )
            end

            DataStoreValues.CheckKey(context, keyName :: string, false)
        end

        DataStoreRequests.SendAsync(context, {
            Types = {"OrderedRead"},
            Amount = #list,
            Queue = "OrderedGet",
        })

        local values = getValues()
        local result = {}
        for _, keyName in list :: {string} do
            local value = values[scopePrefix .. keyName]
            if value ~= nil then
                result[keyName] = {value = value}
            end
        end

        return result
    end

    function store.OnUpdate(self: unknown, key: unknown, callback: unknown): Connection
        checkSelf(self, store, "OnUpdate")

        local keyName = toText(key, 1)
        local listener = checkCallback(callback, 2)
        DataStoreValues.CheckKey(getContext("OnUpdate"), keyName, false)

        return connect(getTarget(scopePrefix .. keyName), listener)
    end

    function store.GetSortedAsync(
        self: unknown,
        ascending: unknown,
        pageSize: unknown,
        minValue: unknown,
        maxValue: unknown
    ): Pages
        checkSelf(self, store, "GetSortedAsync")

        if ascending == nil then
            error("Argument 1 missing or nil", 0)
        end

        if pageSize == nil then
            error("Argument 2 missing or nil", 0)
        end

        local size = tonumber(pageSize)
        if size == nil then
            error(`Unable to cast {getTypeName(pageSize)} to int`, 0)
        end

        local context = getContext("GetSortedAsync")
        size = math.floor(size)

        if size < 1 then
            DataStoreRequests.Fail(context, "PageSizeGreater", "106: PageSize must be within a predefined range")
        end

        if size > MAX_SORTED_PAGE_SIZE then
            DataStoreRequests.Fail(context, "PageSizeLesser", "106: PageSize must be within a predefined range")
        end

        if minValue ~= nil and not isInteger(minValue) then
            DataStoreRequests.Fail(context, "MinValueInvalid", "106: MaxValue and MinValue must be integers.")
        end

        if maxValue ~= nil and not isInteger(maxValue) then
            DataStoreRequests.Fail(context, "MaxValueInvalid", "106: MaxValue and MinValue must be integers.")
        end

        local min = minValue :: number?
        local max = maxValue :: number?
        if min ~= nil and max ~= nil and min > max then
            DataStoreRequests.Fail(
                context,
                "MinMaxOrderInvalid",
                "107: MaxValue must be greater than or equal to MinValue."
            )
        end

        local isAscending = ascending ~= false

        local function isBefore(a: OrderedItem, b: OrderedItem): boolean
            if a.value ~= b.value then
                return if isAscending then a.value < b.value else a.value > b.value
            end

            return if isAscending then a.key < b.key else a.key > b.key
        end

        local function fetchAsync(cursor: string?): ({any}, string?)
            DataStoreRequests.SendAsync(context, {
                Types = {"GetSortedAsync", "OrderedList"},
                Queue = "OrderedGet",
            })

            local list: {OrderedItem} = {}
            for fullKey, value in getValues() do
                if string.sub(fullKey, 1, #scopePrefix) ~= scopePrefix then
                    continue
                end

                if (min == nil or value >= min) and (max == nil or value <= max) then
                    table.insert(list, {key = string.sub(fullKey, #scopePrefix + 1), value = value})
                end
            end

            table.sort(list, isBefore)

            local after = readCursor(context, cursor)
            local isAfter = nil
            if after ~= nil then
                local valueText, keyName = string.match(after, "^([^:]+):(.*)$")
                local start: OrderedItem = {key = keyName or "", value = tonumber(valueText) or 0}

                isAfter = function(item: OrderedItem): boolean
                    return isBefore(start, item)
                end
            end

            return slice(list, size :: number, isAfter, function(item: OrderedItem): string
                return `{string.format("%.17g", item.value)}:{item.key}`
            end)
        end

        return createPagesAsync(fetchAsync, nil, false)
    end

    store.Name = name
    store.ClassName = "OrderedDataStore"

    return (table.freeze(store) :: any) :: OrderedDataStore
end

--[[
    Returns Pages of DataStoreInfo for each standard data store that holds at least one key.
]]
function DataStores.ListDataStoresAsync(prefix: string, pageSize: unknown, cursor: string?): Pages
    local context: Context = {Api = "ListDataStoresAsync", Store = ""}
    local size = toPageSize(pageSize, DEFAULT_STORE_PAGE_SIZE)

    local function fetchAsync(pageCursor: string?): ({any}, string?)
        DataStoreRequests.SendAsync(context, {Types = {"ListAsync", "StandardList"}})

        local after = readCursor(context, pageCursor)
        local names: {string} = {}

        for storeName, data in standardData do
            if data == nil or storeName == "" or next(data.Entries) == nil then
                continue
            end

            if string.sub(storeName, 1, #prefix) == prefix then
                table.insert(names, storeName)
            end
        end

        table.sort(names)

        local isAfter = if after == nil
            then nil
            else function(storeName: string): boolean
                return storeName > after
            end

        local page, nextCursor = slice(names, size, isAfter, function(storeName: string): string
            return storeName
        end)

        local items = {}
        for _, storeName in page do
            local data = standardData[storeName] :: StoreData
            table.insert(items, table.freeze({
                DataStoreName = storeName,
                CreatedTime = data.Created,
                UpdatedTime = data.Created,
            }))
        end

        return items, nextCursor
    end

    return createPagesAsync(fetchAsync, cursor, true)
end

-- export
return table.freeze(DataStores)