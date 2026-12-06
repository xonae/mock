--!optimize 2
-- xonae

-- dependencies
local process = require("@lute/process")
local task = require("@lute/task")
local Roblox = require("./tests/roblox")

-- constants
local Enum = Roblox.Enum
local Instance = Roblox.Instance
local Vector3 = Roblox.Vector3
local NumberRange = Roblox.NumberRange
local workspace = Roblox.workspace

local UTF8_ERROR = "MessagingService:PublishAsync(): Cannot publish message, can only accept valid UTF-8 characters."
local SIZE_ERROR = "MessagingService:PublishAsync(): Cannot publish, data exceeded 1kb"
local REQUEST_ID = " RequestId: 00%-%x+%-%x+%-00$"

-- variables
local failed = 0
local passed = 0

-- functions

--[[
    Runs `callback` as the test called `name`. The test fails if the callback throws or returns false.
]]
local function test(name: string, callback: () -> (boolean?, string?))
    local success, result, reason = pcall(callback)
    if success and result ~= false then
        passed += 1
        print(name, "OK")
        return
    end

    failed += 1
    print(`{name} FAIL {if success then reason else result}`)
end

--[[
    Throws if `actual` is not `expected`.
]]
local function expectEqual(actual: any, expected: any, label: string?)
    if actual ~= expected then
        error(`{label or "value"}: expected {tostring(expected)}, got {tostring(actual)}`, 2)
    end
end

--[[
    Throws if `condition` is not true.
]]
local function expect(condition: any, label: string)
    if not condition then
        error(label, 2)
    end
end

--[[
    Throws if `callback` does not throw `message`.
]]
local function expectError(callback: () -> ...any, message: string)
    local success, result = pcall(callback)
    if success then
        error(`expected error "{message}", got success`, 2)
    end

    if tostring(result) ~= message then
        error(`expected error "{message}", got "{tostring(result)}"`, 2)
    end
end

--[[
    Throws if `callback` does not throw an error that matches `pattern`.
]]
local function expectErrorMatch(callback: () -> ...any, pattern: string)
    local success, result = pcall(callback)
    if success then
        error(`expected error matching "{pattern}", got success`, 2)
    end

    if string.match(tostring(result), pattern) == nil then
        error(`expected error matching "{pattern}", got "{tostring(result)}"`, 2)
    end
end

--[[
    Throws if `callback` throws.
]]
local function expectOk(callback: () -> ...any)
    local success, result = pcall(callback)
    if not success then
        error(`expected success, got "{tostring(result)}"`, 2)
    end
end

--[[
    Returns the number of values in `...`.
]]
local function count(...: any): number
    return select("#", ...)
end

--[[
    Returns a nested table that is `depth` levels deep.
]]
local function nest(depth: number): {[string]: any}
    local root = {}
    local current = root
    for _ = 1, depth - 1 do
        current.n = {}
        current = current.n
    end

    return root
end

--[[
    Returns a table with an array part and a dictionary part.
]]
local function mixedTable(): {[any]: number}
    local t: {[any]: number} = {1}
    t.a = 2
    return t
end

--[[
    Loads a fresh copy of the mock with no latency and high server limits.
]]
local function load(): any
    local Mock = Roblox.loadMock()
    Mock.Config.Latency = 0
    Mock.Config.ServerUsers = 1000
    return Mock
end

-- tests: package

test("Package exposes the services and Config", function()
    local Mock = Roblox.loadMock()
    expect(Mock.DataStoreService ~= nil, "DataStoreService")
    expect(Mock.MemoryStoreService ~= nil, "MemoryStoreService")
    expect(Mock.MessagingService ~= nil, "MessagingService")
    expectEqual(typeof(Mock.Config), "table", "Config")
    expectErrorMatch(function()
        Mock.Other = 1
    end, "attempt to modify a readonly table$")
end)

test("Config fields are optional and writable", function()
    local Mock = Roblox.loadMock()
    Mock.Config.ConcurrentUsers = 5
    Mock.Config.LifetimeUsers = 5
    Mock.Config.ServerUsers = 5
    Mock.Config.ServerCount = 5
    Mock.Config.Latency = NumberRange.new(0, 0)
    expectEqual(Mock.Config.ServerCount, 5)
end)

test("Latency defaults to one frame", function()
    local Mock = Roblox.loadMock()
    local finished = false
    task.spawn(function()
        Mock.MemoryStoreService:GetHashMap("lat"):SetAsync("k", 1, 60)
        finished = true
    end)
    expectEqual(finished, false, "yielded")
    task.wait()
    task.wait()
    expectEqual(finished, true, "finished")
end)

test("Latency number and NumberRange", function()
    local Mock = load()
    local map = Mock.MemoryStoreService:GetHashMap("lat")
    Mock.Config.Latency = 0.2
    local started = os.clock()
    map:SetAsync("k", 1, 60)
    expect(os.clock() - started >= 0.19, "number latency")

    Mock.Config.Latency = NumberRange.new(0.1, 0.15)
    started = os.clock()
    map:SetAsync("k", 1, 60)
    local elapsed = os.clock() - started
    expect(elapsed >= 0.09 and elapsed < 0.4, `range latency {elapsed}`)
end)

-- tests: MessagingService

test("Messaging rejects bad topics", function()
    local MS = load().MessagingService
    expectError(function()
        MS:PublishAsync("", "x")
    end, "MessagingService: Topic names cannot be empty.")
    expectError(function()
        MS:PublishAsync(string.rep("a", 81), "x")
    end, "MessagingService: Topic names cannot be more than 80 characters.")
    expectError(function()
        MS:PublishAsync(nil, "x")
    end, "Argument 1 missing or nil")
    expectError(function()
        MS.PublishAsync(nil, "t", 1)
    end, "Expected ':' not '.' calling member function PublishAsync")
    expectOk(function()
        MS:PublishAsync(string.rep("a", 80), "x")
        MS:PublishAsync(123, "x")
        MS:PublishAsync(true, "x")
    end)
end)

test("Messaging rejects values it can not send", function()
    local MS = load().MessagingService
    for _, value in {workspace, print, Vector3.zero, Enum.KeyCode.A, "\255", {a = workspace}, {a = {Vector3.zero}}, {["\255"] = 1}} do
        expectError(function()
            MS:PublishAsync("t", value)
        end, UTF8_ERROR)
    end

    expectError(function()
        MS:PublishAsync("t", {[true] = 1})
    end, "Invalid table key type used")

    local cyclic = {}
    cyclic.self = cyclic
    expectError(function()
        MS:PublishAsync("t", cyclic)
    end, "tables cannot be cyclic")
    expectError(function()
        MS:PublishAsync("t", nest(600))
    end, "Max lua stack size reached")
    expectOk(function()
        MS:PublishAsync("t", nil)
        MS:PublishAsync("t", buffer.create(4))
        MS:PublishAsync("t", 0 / 0)
        MS:PublishAsync("t", {[1.5] = 1})
    end)
end)

test("Messaging size limits", function()
    local MS = load().MessagingService
    expectOk(function()
        MS:PublishAsync("t", string.rep("a", 1024))
        MS:PublishAsync("t", string.rep('"', 513))
        MS:PublishAsync("t", {string.rep("a", 936)})
        MS:PublishAsync("t", table.create(469, 1))
    end)
    expectError(function()
        MS:PublishAsync("t", string.rep("a", 1025))
    end, SIZE_ERROR)
    expectError(function()
        MS:PublishAsync("t", string.rep('"', 515))
    end, "The message is too long.")
    expectError(function()
        MS:PublishAsync("t", {string.rep("a", 938)})
    end, SIZE_ERROR)
end)

test("Messaging subscribe argument errors", function()
    local MS = load().MessagingService
    expectError(function()
        MS:SubscribeAsync("t", nil)
    end, "Argument 2 missing or nil")
    expectError(function()
        MS:SubscribeAsync("t", 5)
    end, "Unable to cast double to Function")
    expectError(function()
        MS:SubscribeAsync(nil, print)
    end, "Argument 1 missing or nil")
    expectError(function()
        MS:SubscribeAsync("", print)
    end, "MessagingService: Topic names cannot be empty.")
end)

test("Messaging delivers JSON copies after publish returns", function()
    local MS = load().MessagingService
    local received = {}
    local connection = MS:SubscribeAsync("t", function(message)
        table.insert(received, message)
    end)

    MS:PublishAsync("t", mixedTable())
    expectEqual(#received, 0, "deferred delivery")
    task.wait()
    MS:PublishAsync("t", {1, nil, 3})
    MS:PublishAsync("t", math.huge)
    MS:PublishAsync("t", nil)
    MS:PublishAsync("other", "skip")
    task.wait()

    expectEqual(#received, 4, "count")
    expectEqual(received[1].Data[1], 1)
    expectEqual(received[1].Data.a, nil, "mixed keys dropped")
    expectEqual(received[2].Data[3], 3)
    expectEqual(received[2].Data[2], nil)
    expectEqual(received[3].Data, math.huge)
    expectEqual(received[4].Data, nil)
    expect(math.abs(received[1].Sent - os.time()) < 5, "Sent is a Unix time")
    expectEqual(connection.Connected, true)
end)

test("Messaging gives each subscriber its own copy", function()
    local MS = load().MessagingService
    local a, b
    MS:SubscribeAsync("t", function(message)
        a = message.Data
    end)
    MS:SubscribeAsync("t", function(message)
        b = message.Data
    end)
    MS:PublishAsync("t", {x = 1})
    task.wait()
    expect(a ~= nil and b ~= nil and a ~= b, "distinct tables")
end)

test("Messaging disconnect stops delivery", function()
    local MS = load().MessagingService
    local calls = 0
    local connection = MS:SubscribeAsync("t", function()
        calls += 1
    end)
    MS:PublishAsync("t", 1)
    task.wait()
    connection:Disconnect()
    connection:Disconnect()
    MS:PublishAsync("t", 2)
    task.wait()
    expectEqual(calls, 1, "calls")
    expectEqual(connection.Connected, false)
end)

test("Messaging subscription limit scales with players", function()
    local Mock = load()
    Mock.Config.ServerUsers = 0
    local MS = Mock.MessagingService
    local connections = {}
    for i = 1, 20 do
        table.insert(connections, MS:SubscribeAsync(`t{i}`, print))
    end

    expectError(function()
        MS:SubscribeAsync("t21", print)
    end, "MessagingService:SubscribeAsync(): Too many subscriptions based on the current players.")

    Mock.Config.ServerUsers = 1
    for i = 1, 8 do
        table.insert(connections, MS:SubscribeAsync(`u{i}`, print))
    end

    expectError(function()
        MS:SubscribeAsync("u9", print)
    end, "MessagingService:SubscribeAsync(): Too many subscriptions based on the current players.")

    connections[1]:Disconnect()
    expectOk(function()
        MS:SubscribeAsync("again", print)
    end)
end)

test("Messaging publish limit", function()
    local Mock = load()
    Mock.Config.ServerUsers = 0
    local MS = Mock.MessagingService
    local ok, errorMessage, done = 0, nil, 0
    for i = 1, 700 do
        task.spawn(function()
            local success, result = pcall(MS.PublishAsync, MS, "t", i)
            if success then
                ok += 1
            else
                errorMessage = result
            end
            done += 1
        end)
    end

    while done < 700 do
        task.wait()
    end

    expect(ok >= 595 and ok <= 605, `published {ok}`)
    expectEqual(errorMessage, "MessagingService:PublishAsync(): Too many publish requests, please retry later.")
end)

test("Messaging subscribe request limit", function()
    local MS = load().MessagingService
    local errorMessage
    for _ = 1, 300 do
        local success, result = pcall(MS.SubscribeAsync, MS, "t", print)
        if not success then
            errorMessage = result
            break
        end
        result:Disconnect()
    end

    expectEqual(errorMessage, "MessagingService:SubscribeAsync(): Too many subscribe requests, please retry later.")
end)

-- tests: DataStoreService

test("DataStore name and scope errors", function()
    local DSS = load().DataStoreService
    expectError(function()
        DSS:GetDataStore("")
    end, "DataStore name can't be empty string")
    expectError(function()
        DSS:GetDataStore(string.rep("a", 51))
    end, "DataStore name is too long")
    expectError(function()
        DSS:GetDataStore(nil)
    end, "Argument 1 missing or nil")
    expectError(function()
        DSS:GetDataStore("x", "")
    end, "DataStore scope can't be empty string")
    expectError(function()
        DSS:GetDataStore("x", string.rep("s", 51))
    end, "DataStore scope is too long")
    expectError(function()
        DSS:GetDataStore("x", "global", Instance.new("Folder"))
    end, "510: Options instance not of type DataStoreOptions")
    expectError(function()
        DSS:GetDataStore("x", "global", {})
    end, "Unable to cast value to Object")
    expectError(function()
        DSS.GetDataStore(nil, "x")
    end, "Expected ':' not '.' calling member function GetDataStore")
    expectEqual(DSS:GetDataStore(5).Name, "5")
    expectEqual(DSS:GetDataStore(string.rep("a", 50)).ClassName, "DataStore")
end)

test("DataStore AllScopes requires an empty scope", function()
    local DSS = load().DataStoreService
    local options = Instance.new("DataStoreOptions")
    options.AllScopes = true
    for _, scope in {"global", "x"} do
        expectError(function()
            DSS:GetDataStore("x", scope, options)
        end, "DataStore scope should be an empty string allScopes is set to true")
    end

    expectError(function()
        DSS:GetDataStore("x", nil, options)
    end, "DataStore scope should be an empty string allScopes is set to true")
    expectEqual(DSS:GetDataStore("x", "", options).Name, "x")
end)

test("DataStore objects are shared", function()
    local DSS = load().DataStoreService
    expect(DSS:GetDataStore("x") == DSS:GetDataStore("x"), "same store")
    expect(DSS:GetDataStore("x", "global") == DSS:GetDataStore("x"), "global scope")
    expect(DSS:GetOrderedDataStore("x") == DSS:GetOrderedDataStore("x"), "same ordered store")
    expectEqual(DSS:GetOrderedDataStore("x").ClassName, "OrderedDataStore")
    local global = DSS:GetGlobalDataStore()
    expectEqual(global.ClassName, "DataStore")
    expectEqual(global.Name, "")
end)

test("DataStore key errors", function()
    local store = load().DataStoreService:GetDataStore("x")
    expectError(function()
        store:SetAsync("", 1)
    end, "101: Key name can't be empty.")
    expectError(function()
        store:SetAsync(string.rep("k", 51), 1)
    end, "102: Key name exceeds the 50 character limit.")
    expectError(function()
        store:GetAsync("")
    end, "101: Key name can't be empty.")
    expectError(function()
        store:SetAsync(nil, 1)
    end, "Argument 1 missing or nil")
    expectError(function()
        store:RemoveAsync("")
    end, "101: Key name can't be empty.")
    expectError(function()
        store.GetAsync(nil, "x")
    end, "Expected ':' not '.' calling member function GetAsync")
end)

test("DataStore value errors name the top level type", function()
    local store = load().DataStoreService:GetDataStore("x")
    local cases = {
        {workspace, "Instance"},
        {print, "Function"},
        {Vector3.zero, "Vector3"},
        {Enum.KeyCode.A, "token"},
        {Roblox.CFrame.new(), "CoordinateFrame"},
        {Roblox.Color3.new(), "Color3"},
        {{a = workspace}, "Dictionary"},
        {{workspace}, "Array"},
        {{"\255"}, "Array"},
        {"\255", "string"},
        {{["\255"] = 1}, "Dictionary"},
    }

    for _, case in cases do
        expectError(function()
            store:SetAsync("k", case[1])
        end, `104: Cannot store {case[2]} in data store. Data stores can only accept valid UTF-8 characters.`)
    end

    expectError(function()
        store:SetAsync("k", nil)
    end, "Argument 2 missing or nil")
    expectError(function()
        store:SetAsync("k", {[true] = 1})
    end, "Invalid table key type used")

    local cyclic = {}
    cyclic.self = cyclic
    expectError(function()
        store:SetAsync("k", cyclic)
    end, "tables cannot be cyclic")
    expectError(function()
        store:SetAsync("k", nest(500))
    end, "Max lua stack size reached")
end)

test("DataStore value size limit", function()
    local store = load().DataStoreService:GetDataStore("x")
    expectOk(function()
        store:SetAsync("k", string.rep("a", 4194301))
    end)
    expectError(function()
        store:SetAsync("k", string.rep("a", 4194302))
    end, "105: Serialized value exceeds 4MB limit.")
    expectError(function()
        store:SetAsync("k", {string.rep("a", 4194300)})
    end, "105: Serialized value exceeds 4MB limit.")
end)

test("DataStore user id and metadata errors", function()
    local store = load().DataStoreService:GetDataStore("x")
    expectError(function()
        store:SetAsync("k", 1, "x")
    end, "Unable to cast string to Array")
    expectError(function()
        store:SetAsync("k", 1, {a = 1})
    end, "Unable to cast Dictionary to Array")
    expectError(function()
        store:SetAsync("k", 1, {"x"})
    end, "513: Attribute userId format is invalid")
    expectError(function()
        store:SetAsync("k", 1, {1, 2, 3, 4, 5})
    end, "512: UserID size exceeds limit of 4")
    expectError(function()
        store:SetAsync("k", 1, nil, Instance.new("DataStoreGetOptions"))
    end, "Argument 4 is invalid: expected 'DataStoreSetOptions' instance type")

    local options = Instance.new("DataStoreSetOptions")
    options:SetMetadata({a = string.rep("x", 250), b = string.rep("y", 60)})
    expectError(function()
        store:SetAsync("k", 1, nil, options)
    end, "511: Metadata attribute size exceeds 300 bytes limit.")
end)

test("DataStore errors print the live warning", function()
    local store = load().DataStoreService:GetDataStore("warned")
    table.clear(Roblox.warnings)
    pcall(store.SetAsync, store, "", 1)
    expectEqual(
        Roblox.warnings[1],
        "DataStoreService: KeyNameEmpty: Key name can't be empty. API: SetAsync, Data Store: warned"
    )
    pcall(store.SetAsync, store, "k", 1, {1, 2, 3, 4, 5})
    expectEqual(
        Roblox.warnings[2],
        "DataStoreService: UserIdLimitExceeded: UserID size exceeds limit of 4. API: SetAsync, Data Store: warned"
    )
end)

test("DataStore set and get with key info", function()
    local store = load().DataStoreService:GetDataStore("x")
    local options = Instance.new("DataStoreSetOptions")
    options:SetMetadata({tag = "a", n = 1})
    local version = store:SetAsync("k", {x = 1}, {111, 222}, options)
    expect(string.match(version, "^%x+%.0000000001%.%x+%.01$") ~= nil, `version {version}`)

    local value, info = store:GetAsync("k")
    expectEqual(value.x, 1)
    expectEqual(info.Version, version)
    expectEqual(info:GetUserIds()[2], 222)
    expectEqual(info:GetMetadata().tag, "a")
    expect(info.CreatedTime <= info.UpdatedTime, "times")
    expect(math.abs(info.CreatedTime - Roblox.now()) < 5000, "created now")
    expectEqual(count(store:GetAsync("missing")), 0, "missing returns nothing")
end)

test("DataStore GetAsync caches for four seconds without yielding", function()
    local store = load().DataStoreService:GetDataStore("x")
    store:SetAsync("k", 1)
    local yielded = true
    task.spawn(function()
        store:GetAsync("k")
        yielded = false
    end)
    expectEqual(yielded, false, "cached read yields")

    local nocache = Instance.new("DataStoreGetOptions")
    nocache.UseCache = false
    local fresh = true
    task.spawn(function()
        store:GetAsync("k", nocache)
        fresh = false
    end)
    expectEqual(fresh, true, "uncached read yields")
end)

test("DataStore values round trip through JSON", function()
    local store = load().DataStoreService:GetDataStore("x")
    store:SetAsync("mixed", mixedTable())
    store:SetAsync("sparse", {1, nil, 3})
    store:SetAsync("float", {[1.5] = 1})
    store:SetAsync("inf", math.huge)
    store:SetAsync("buffer", buffer.fromstring("hi"))
    store:SetAsync("thread", {a = coroutine.create(print), b = 1})

    local mixed = store:GetAsync("mixed")
    expectEqual(mixed[1], 1)
    expectEqual(mixed.a, nil, "mixed key dropped")
    expectEqual(store:GetAsync("sparse")[3], 3)
    expectEqual(store:GetAsync("float")["1"], 1)
    expectEqual(store:GetAsync("inf"), math.huge)
    expectEqual(buffer.tostring(store:GetAsync("buffer")), "hi")
    expectEqual(store:GetAsync("thread").b, 1)

    local first = store:GetAsync("mixed")
    first[1] = 99
    expectEqual(store:GetAsync("mixed")[1], 1, "copies")
end)

test("DataStore IncrementAsync", function()
    local store = load().DataStoreService:GetDataStore("x")
    local value, info = store:IncrementAsync("n")
    expectEqual(value, 1)
    expect(info ~= nil, "key info")
    expectEqual(store:IncrementAsync("n", 3), 4)
    expectEqual(store:IncrementAsync("a", 1.5), 2)
    expectEqual(store:IncrementAsync("b", -1.5), -2)
    expectEqual(store:IncrementAsync("c", 2.5), 3)
    expectEqual(store:IncrementAsync("d", "5"), 5)
    expectError(function()
        store:IncrementAsync("e", "x")
    end, "Unable to cast string to int")

    store:SetAsync("table", {})
    expectError(function()
        store:IncrementAsync("table", 1)
    end, "502: API Services rejected request with error. Error code: 24 Reason: Key value is not numeric.")
    store:SetAsync("inf", math.huge)
    expectError(function()
        store:IncrementAsync("inf", 1)
    end, "502: API Services rejected request with error. Error code: 24 Reason: Key value is not numeric.")
end)

test("DataStore UpdateAsync", function()
    local store = load().DataStoreService:GetDataStore("x")
    local seenValue, seenInfo = "unset", "unset"
    local value, info = store:UpdateAsync("k", function(old, keyInfo)
        seenValue, seenInfo = old, keyInfo
        return 1
    end)
    expectEqual(seenValue, nil)
    expectEqual(seenInfo, nil)
    expectEqual(value, 1)

    value, info = store:UpdateAsync("k", function(old)
        return {x = old + 1}, {5}, {m = 1}
    end)
    expectEqual(value.x, 2)
    expectEqual(info:GetUserIds()[1], 5)
    expectEqual(info:GetMetadata().m, 1)

    expectEqual(count(store:UpdateAsync("k", function()
        return nil
    end)), 1, "cancel returns nil")
end)

test("DataStore UpdateAsync transform failures", function()
    local store = load().DataStoreService:GetDataStore("x")
    expectEqual(count(store:UpdateAsync("k", function()
        error("boom")
    end)), 0, "error returns nothing")
    expectEqual(count(store:UpdateAsync("k", function()
        task.wait()
        return 1
    end)), 0, "yield returns nothing")
    expectEqual(count(store:GetAsync("k")), 0, "nothing saved")
    task.wait()

    expectError(function()
        store:UpdateAsync("k", function()
            return workspace
        end)
    end, "104: Cannot store  in data store. Data stores can only accept valid UTF-8 characters.")
    expectError(function()
        store:UpdateAsync("k", function()
            return 1, {"x"}
        end)
    end, "513: Attribute userId format is invalid")
    expectError(function()
        store:UpdateAsync("k", function()
            return 1, "x"
        end)
    end, "513: Attribute userId format is invalid")
    expectError(function()
        store:UpdateAsync("k", function()
            return 1, nil, "x"
        end)
    end, "513: Attribute metadata format is invalid")
    expectError(function()
        store:UpdateAsync("k", nil)
    end, "Argument 2 missing or nil")
    expectError(function()
        store:UpdateAsync("k", 5)
    end, "Unable to cast double to Function")
end)

test("DataStore RemoveAsync", function()
    local store = load().DataStoreService:GetDataStore("x")
    store:SetAsync("k", "v")
    local value, info = store:RemoveAsync("k")
    expectEqual(value, "v")
    expect(info ~= nil, "key info")
    expectEqual(count(store:RemoveAsync("k")), 0, "remove again")
    expectEqual(count(store:RemoveAsync("never")), 0, "remove missing")
    expectEqual(count(store:GetAsync("k")), 0, "get removed")
end)

test("DataStore versions in the same hour overwrite", function()
    local store = load().DataStoreService:GetDataStore("x")
    store:SetAsync("k", 1)
    store:SetAsync("k", 2)
    local latest = store:SetAsync("k", 3)
    local items = store:ListVersionsAsync("k"):GetCurrentPage()
    expectEqual(#items, 1, "versions")
    expectEqual(items[1].Version, latest)
    expectEqual(items[1].IsDeleted, false)
end)

test("DataStore removal keeps a tombstone version", function()
    local store = load().DataStoreService:GetDataStore("x")
    store:SetAsync("k", 1)
    store:RemoveAsync("k")
    local items = store:ListVersionsAsync("k"):GetCurrentPage()
    expectEqual(#items, 2)
    expectEqual(items[2].IsDeleted, true)
    expectEqual(count(store:GetVersionAsync("k", items[2].Version)), 0, "tombstone")

    store:SetAsync("k", 2)
    items = store:ListVersionsAsync("k"):GetCurrentPage()
    expectEqual(#items, 2, "recreate replaces the tombstone")
    expectEqual(items[2].IsDeleted, false)
end)

test("DataStore GetVersionAsync", function()
    local store = load().DataStoreService:GetDataStore("x")
    local first = store:SetAsync("k", 1)
    store:SetAsync("k", 2)
    expectEqual(store:GetVersionAsync("k", ""), 2, "empty version reads latest")
    expectEqual(count(store:GetVersionAsync("k", first)), 0, "overwritten version")
    expectError(function()
        store:GetVersionAsync("k", "nope")
    end, "502: API Services rejected request with error. Error code: 25 Reason: The provided version is not valid.")
    expectError(function()
        store:GetVersionAsync("k", nil)
    end, "Argument 2 missing or nil")
end)

test("DataStore ListVersionsAsync options", function()
    local store = load().DataStoreService:GetDataStore("x")
    store:SetAsync("k", 1)
    store:RemoveAsync("k")
    expectError(function()
        store:ListVersionsAsync("never")
    end, "502: API Services rejected request with error. Error code: 11 Reason: The requested key does not exist.")

    local descending = store:ListVersionsAsync("k", Enum.SortDirection.Descending)
    expectEqual(descending:GetCurrentPage()[1].IsDeleted, true, "descending order")
    expectEqual(descending.IsFinished, false, "descending lists end with an empty page")
    descending:AdvanceToNextPageAsync()
    expectEqual(#descending:GetCurrentPage(), 0)
    expectEqual(descending.IsFinished, true)

    local pages = store:ListVersionsAsync("k", nil, nil, nil, 1)
    expectEqual(#pages:GetCurrentPage(), 1)
    pages:AdvanceToNextPageAsync()
    expectEqual(pages.IsFinished, true)
    expectError(function()
        pages:AdvanceToNextPageAsync()
    end, "No pages to advance to")

    expectEqual(#store:ListVersionsAsync("k", nil, 2e12, 1e12):GetCurrentPage(), 0, "min above max")
end)

test("DataStore GetVersionAtTimeAsync", function()
    local store = load().DataStoreService:GetDataStore("x")
    store:SetAsync("k", 1)
    local now = Roblox.now()
    expectEqual(count(store:GetVersionAtTimeAsync("k", 1e12)), 0, "before creation")
    expectEqual(store:GetVersionAtTimeAsync("k", now + 1000), 1, "a second later")
    expectError(function()
        store:GetVersionAtTimeAsync("k", -1)
    end, "InvalidTimestamp: Timestamp must be positive and not more than ten minutes in the future.")
    expectError(function()
        store:GetVersionAtTimeAsync("k", now + 11 * 60000)
    end, "InvalidTimestamp: Timestamp must be positive and not more than ten minutes in the future.")
end)

test("DataStore RemoveVersionAsync", function()
    local store = load().DataStoreService:GetDataStore("x")
    local version = store:SetAsync("k", 1)
    expectEqual(count(store:RemoveVersionAsync("k", version)), 0)
    expectEqual(count(store:GetAsync("k")), 0, "latest removed")
    expectEqual(store:ListVersionsAsync("k"):GetCurrentPage()[1].IsDeleted, true)
    expectError(function()
        store:RemoveVersionAsync("k", "x")
    end, "502: API Services rejected request with error. Error code: 25 Reason: The provided version is not valid.")
end)

test("DataStore ListKeysAsync", function()
    local store = load().DataStoreService:GetDataStore("x")
    for _, key in {"a1", "a2", "a3", "b1"} do
        store:SetAsync(key, 1)
    end
    store:RemoveAsync("a3")

    local pages = store:ListKeysAsync("a", 2)
    local names = {}
    while true do
        for _, key in pages:GetCurrentPage() do
            table.insert(names, key.KeyName)
        end
        if pages.IsFinished then
            break
        end
        expect(pages.Cursor ~= "", "cursor while not finished")
        pages:AdvanceToNextPageAsync()
    end

    expectEqual(table.concat(names, ","), "a1,a2,a3")
    expectEqual(pages.Cursor, "")
    expectEqual(#store:ListKeysAsync("a", 0, "", true):GetCurrentPage(), 2, "exclude deleted")
    expectError(function()
        store:ListKeysAsync("", 3, "garbage")
    end, "502: API Services rejected request with error. Error code: 32 Reason: The provided exclusive start key is not valid.")
end)

test("DataStore scopes and AllScopes", function()
    local DSS = load().DataStoreService
    DSS:GetDataStore("x"):SetAsync("k", 1)
    DSS:GetDataStore("x", "other"):SetAsync("k", 2)

    local options = Instance.new("DataStoreOptions")
    options.AllScopes = true
    local all = DSS:GetDataStore("x", "", options)
    expectEqual(all:GetAsync("global/k"), 1)
    expectEqual(all:GetAsync("other/k"), 2)
    expectError(function()
        all:GetAsync("k")
    end, "518: Invalid key format with allScopes = true.")

    local names = {}
    for _, key in all:ListKeysAsync():GetCurrentPage() do
        table.insert(names, key.KeyName)
    end
    expectEqual(table.concat(names, ","), "global/k,other/k")
end)

test("DataStore OnUpdate fires on local changes", function()
    local store = load().DataStoreService:GetDataStore("x")
    local calls = {}
    local connection = store:OnUpdate("k", function(...)
        table.insert(calls, table.pack(...))
    end)
    store:SetAsync("k", 1)
    store:IncrementAsync("k", 1)
    store:RemoveAsync("k")
    task.wait()
    connection:Disconnect()
    store:SetAsync("k", 5)
    task.wait()

    expectEqual(#calls, 3)
    expectEqual(calls[1][1], 1)
    expectEqual(calls[2][1], 2)
    expectEqual(calls[3].n, 2, "remove passes nil, nil")
    expectEqual(calls[3][1], nil)
end)

test("DataStore BatchGetAsync is not supported on standard stores", function()
    local store = load().DataStoreService:GetDataStore("x")
    expectError(function()
        store:BatchGetAsync({"a"})
    end, '{"errorType":"BatchGetUnsupportedOperation","errorMessage":"BatchGetAsync is not supported.","callbackMessage":"BatchGetAsync is not supported."}')
end)

test("DataStore ListDataStoresAsync", function()
    local DSS = load().DataStoreService
    DSS:GetDataStore("alpha"):SetAsync("k", 1)
    DSS:GetDataStore("beta"):SetAsync("k", 1)
    DSS:GetDataStore("empty")
    local names = {}
    for _, info in DSS:ListDataStoresAsync():GetCurrentPage() do
        table.insert(names, info.DataStoreName)
        expect(info.CreatedTime <= info.UpdatedTime, "times")
    end
    expectEqual(table.concat(names, ","), "alpha,beta")
    expectEqual(#DSS:ListDataStoresAsync("al"):GetCurrentPage(), 1, "prefix")
end)

test("OrderedDataStore value errors", function()
    local store = load().DataStoreService:GetOrderedDataStore("x")
    local cases = {
        {1.5, "double"},
        {"x", "string"},
        {{}, "Array"},
        {{a = 1}, "Dictionary"},
        {true, "bool"},
        {buffer.create(1), "buffer"},
        {Vector3.zero, "Vector3"},
        {workspace, "Instance"},
        {0 / 0, "double"},
        {math.huge, "double"},
    }

    for _, case in cases do
        expectError(function()
            store:SetAsync("k", case[1])
        end, `103: {case[2]} is not allowed in data stores.`)
    end

    expectError(function()
        store:SetAsync("k", 1, {1})
    end, "517: Additional parameter UserIds not allowed")
    expectError(function()
        store:SetAsync("k", nil)
    end, "Argument 2 missing or nil")
end)

test("OrderedDataStore basic operations", function()
    local store = load().DataStoreService:GetOrderedDataStore("x")
    expectEqual(count(store:SetAsync("a", 10)), 0, "set returns nothing")
    expectEqual(store:GetAsync("a"), 10)
    expectEqual(count(store:GetAsync("missing")), 0)
    expectEqual(store:IncrementAsync("a", 1.5), 12)
    expectEqual(store:IncrementAsync("new"), 1)

    local seen
    expectEqual(store:UpdateAsync("a", function(...)
        seen = table.pack(...)
        return (...) * 2
    end), 24)
    expectEqual(seen.n, 1, "transform gets only the value")
    expectEqual(store:UpdateAsync("a", function()
        return nil
    end), nil)
    expectError(function()
        store:UpdateAsync("a", function()
            return 1.5
        end)
    end, "103: double is not allowed in data stores.")

    expectEqual(store:RemoveAsync("a"), 24)
    expectEqual(count(store:RemoveAsync("a")), 0)
end)

test("OrderedDataStore GetSortedAsync", function()
    local store = load().DataStoreService:GetOrderedDataStore("x")
    for key, value in {a = 10, b = 10, c = 5, d = -3, e = 20} do
        store:SetAsync(key, value)
    end

    local function page(pages)
        local parts = {}
        for _, item in pages:GetCurrentPage() do
            table.insert(parts, `{item.key}={item.value}`)
        end
        return table.concat(parts, ",")
    end

    local ascending = store:GetSortedAsync(true, 2)
    expectEqual(page(ascending), "d=-3,c=5")
    ascending:AdvanceToNextPageAsync()
    expectEqual(page(ascending), "a=10,b=10")
    ascending:AdvanceToNextPageAsync()
    expectEqual(page(ascending), "e=20")
    expectEqual(ascending.IsFinished, true)

    expectEqual(page(store:GetSortedAsync(false, 100)), "e=20,b=10,a=10,c=5,d=-3")
    expectEqual(page(store:GetSortedAsync(true, 100, 5, 10)), "c=5,a=10,b=10")
    expectEqual(#store:GetSortedAsync(true, "10"):GetCurrentPage(), 5, "page size string")
end)

test("OrderedDataStore GetSortedAsync errors", function()
    local store = load().DataStoreService:GetOrderedDataStore("x")
    expectError(function()
        store:GetSortedAsync(true, 0)
    end, "106: PageSize must be within a predefined range")
    expectError(function()
        store:GetSortedAsync(true, 101)
    end, "106: PageSize must be within a predefined range")
    expectError(function()
        store:GetSortedAsync(true, 10, 1.5)
    end, "106: MaxValue and MinValue must be integers.")
    expectError(function()
        store:GetSortedAsync(true, 10, "5")
    end, "106: MaxValue and MinValue must be integers.")
    expectError(function()
        store:GetSortedAsync(true, 10, 5, 1)
    end, "107: MaxValue must be greater than or equal to MinValue.")
    expectError(function()
        store:GetSortedAsync(nil, 10)
    end, "Argument 1 missing or nil")
end)

test("OrderedDataStore BatchGetAsync", function()
    local store = load().DataStoreService:GetOrderedDataStore("x")
    store:SetAsync("a", 1)
    store:SetAsync("b", 2)
    local result = store:BatchGetAsync({"a", "missing", "b", "a"})
    expectEqual(result.a.value, 1)
    expectEqual(result.b.value, 2)
    expectEqual(result.missing, nil)

    expectError(function()
        store:BatchGetAsync({})
    end, "OrderedDataStore BatchGetAsync keys array cannot be empty.")
    local keys = {}
    for i = 1, 101 do
        keys[i] = `k{i}`
    end
    expectError(function()
        store:BatchGetAsync(keys)
    end, "OrderedDataStore BatchGetAsync exceeded the 100 key limit.")
    expectError(function()
        store:BatchGetAsync({5})
    end, "513: Attribute keys format is invalid")
    expectError(function()
        store:BatchGetAsync({""})
    end, "101: Key name can't be empty.")
    expectError(function()
        store:BatchGetAsync({a = "x"})
    end, "Unable to cast Dictionary to Array")
end)

test("DataStore budgets follow the server formulas", function()
    local Mock = load()
    Mock.Config.ServerUsers = 0
    local DSS = Mock.DataStoreService
    local RT = Enum.DataStoreRequestType
    expectEqual(DSS:GetRequestBudgetForRequestType(RT.StandardRead), 60)
    expectEqual(DSS:GetRequestBudgetForRequestType(RT.StandardList), 5)
    expectEqual(DSS:GetRequestBudgetForRequestType(RT.OrderedWrite), 30)
    expectEqual(DSS:GetRequestBudgetForRequestType(9), 60, "number argument")
    expectEqual(DSS:GetRequestBudgetForRequestType("StandardRead"), 60, "string argument")
    expectError(function()
        DSS:GetRequestBudgetForRequestType(Enum.KeyCode.A)
    end, "Unable to cast KeyCode to DataStoreRequestType")
    expectError(function()
        DSS:GetRequestBudgetForRequestType(nil)
    end, "Argument 1 missing or nil")
end)

test("DataStore SetRateLimitForRequestType validation", function()
    local DSS = load().DataStoreService
    local RT = Enum.DataStoreRequestType
    local function rate(...)
        local args = table.pack(...)
        return function()
            DSS:SetRateLimitForRequestType(table.unpack(args, 1, args.n))
        end
    end

    expectError(rate(RT.GetAsync, 61, 0), "SetRateLimitForRequestType: proposed base limit 61 for DataStoreRequestType.GetAsync is out of range [0, 60].")
    expectError(rate(RT.GetAsync, -1, 0), "SetRateLimitForRequestType: proposed base limit -1 for DataStoreRequestType.GetAsync is out of range [0, 60].")
    expectError(rate(RT.GetAsync, 10, 41), "SetRateLimitForRequestType: proposed per-player limit 41 for DataStoreRequestType.GetAsync is out of range [0, 40].")
    expectError(rate(RT.UpdateAsync, 10, 0), "SetRateLimitForRequestType: Does not apply to DataStoreRequestType.UpdateAsync.")
    expectError(rate(RT.OnUpdate, 10, 0), "SetRateLimitForRequestType: Does not apply to DataStoreRequestType.OnUpdate.")
    expectError(rate(RT.StandardRead, 10001, 0), "SetRateLimitForRequestType: proposed base limit 10001 for DataStoreRequestType.StandardRead is out of range [0, 10000].")
    expectError(rate(RT.StandardRead, 10, 201), "SetRateLimitForRequestType: proposed per-player limit 201 for DataStoreRequestType.StandardRead is out of range [0, 200].")
    expectError(rate(RT.StandardRead, nil, 0), "Argument 2 missing or nil")
    expectOk(rate(RT.StandardRead, 1.5, 0))
end)

test("DataStore requests queue and then drop", function()
    local Mock = load()
    Mock.Config.ServerUsers = 0
    local DSS = Mock.DataStoreService
    local RT = Enum.DataStoreRequestType
    local store = DSS:GetDataStore("q")
    DSS:SetRateLimitForRequestType(RT.StandardRead, 0, 0)
    DSS:SetRateLimitForRequestType(RT.GetAsync, 0, 0)

    local nocache = Instance.new("DataStoreGetOptions")
    nocache.UseCache = false
    table.clear(Roblox.warnings)

    local done, errors = 0, {}
    for i = 1, 31 do
        task.spawn(function()
            local success, result = pcall(store.GetAsync, store, `k{i}`, nocache)
            if not success then
                table.insert(errors, result)
            end
            done += 1
        end)
    end

    task.wait()
    expectEqual(done, 1, "30 requests wait in the queue")
    expectEqual(errors[1], "301: GetAsync request dropped. Request was throttled but queue was full.")
    expect(string.find(Roblox.warnings[1], "DataStore request was added to queue.", 1, true) ~= nil, "queue warning")

    DSS:SetRateLimitForRequestType(RT.StandardRead, 10000, 0)
    DSS:SetRateLimitForRequestType(RT.GetAsync, 60, 0)
    local started = os.clock()
    while done < 31 and os.clock() - started < 40 do
        task.wait(0.1)
    end
    expectEqual(done, 31, "queue drains")
end)

test("DataStore list requests drop at once when throttled", function()
    local Mock = load()
    local DSS = Mock.DataStoreService
    DSS:SetRateLimitForRequestType(Enum.DataStoreRequestType.StandardList, 0, 0)
    Mock.Config.ServerUsers = 0
    expectError(function()
        DSS:GetDataStore("x"):ListKeysAsync()
    end, "ListKeysAsync request dropped. Request was throttled.")
end)

test("DataStore experience limit", function()
    local Mock = load()
    Mock.Config.ConcurrentUsers = 0
    local store = Mock.DataStoreService:GetDataStore("x")
    local nocache = Instance.new("DataStoreGetOptions")
    nocache.UseCache = false
    local requests, errorMessage = 0, nil
    for i = 1, 400 do
        local success, result = pcall(store.GetAsync, store, `k{i}`, nocache)
        if not success then
            errorMessage = result
            break
        end
        requests += 1
    end

    expect(requests >= 290 and requests <= 310, `requests {requests}`)
    expectEqual(errorMessage, "StandardReadExperienceThrottled: StandardRead request was throttled by experience limits.")
end)

test("DataStore per key write throughput", function()
    local store = load().DataStoreService:GetDataStore("x")
    local big = string.rep("a", 1500000)
    store:SetAsync("k", big)
    store:SetAsync("k", big)
    local finished = false
    task.spawn(function()
        store:SetAsync("k", big)
        finished = true
    end)

    local other = false
    task.spawn(function()
        store:SetAsync("other", big)
        other = true
    end)

    task.wait(0.3)
    expectEqual(finished, false, "same key waits")
    expectEqual(other, true, "other key does not wait")
end)

-- tests: MemoryStoreService

test("MemoryStore objects are shared and look like Instances", function()
    local MS = load().MemoryStoreService
    expect(MS:GetQueue("x") == MS:GetQueue("x"), "same queue")
    expect(MS:GetSortedMap("x") == MS:GetSortedMap("x"), "same sorted map")
    expect(MS:GetHashMap("x") == MS:GetHashMap("x"), "same hash map")
    expectEqual(MS:GetQueue("x").ClassName, "MemoryStoreQueue")
    expectEqual(MS:GetSortedMap("x").ClassName, "MemoryStoreSortedMap")
    expectEqual(MS:GetHashMap("x").Name, "Instance")
    expectError(function()
        MS:GetQueue("x", "a")
    end, "Unable to cast string to int")
    expectError(function()
        MS:GetQueue(nil)
    end, "Argument 1 missing or nil")
end)

test("MemoryStore name errors come from the backend", function()
    local MS = load().MemoryStoreService
    expectErrorMatch(function()
        MS:GetHashMap(""):GetAsync("k")
    end, "^InvalidParameter: The name field is required%." .. REQUEST_ID)
    expectErrorMatch(function()
        MS:GetHashMap(string.rep("n", 129)):GetAsync("k")
    end, "^InvalidParameter: The provided hash map name is not valid%." .. REQUEST_ID)
    expectErrorMatch(function()
        MS:GetSortedMap(string.rep("n", 129)):GetAsync("k")
    end, "^InvalidParameter: The provided sorted map name is not valid%." .. REQUEST_ID)
    expectErrorMatch(function()
        MS:GetQueue(string.rep("n", 129)):GetSizeAsync()
    end, "^InvalidParameter: The provided queue name is not valid%." .. REQUEST_ID)
    expectOk(function()
        MS:GetHashMap(string.rep("n", 128)):GetAsync("k")
    end)
end)

test("HashMap set, get and remove", function()
    local map = load().MemoryStoreService:GetHashMap("x")
    expectEqual(map:SetAsync("k", {a = 1}, 60), false, "new key")
    expectEqual(map:SetAsync("k", {a = 2}, 60), true, "overwrite")
    expectEqual(map:GetAsync("k").a, 2)
    expectEqual(count(map:GetAsync("missing")), 0, "missing returns nothing")
    expectEqual(count(map:RemoveAsync("k")), 0)
    expectEqual(count(map:RemoveAsync("k")), 0, "remove missing")
    map:SetAsync(5, "five", 60)
    expectEqual(map:GetAsync("5"), "five", "number key")
end)

test("HashMap argument and value errors", function()
    local map = load().MemoryStoreService:GetHashMap("x")
    expectErrorMatch(function()
        map:SetAsync("", 1, 60)
    end, "^InvalidParameter: The key field is required%." .. REQUEST_ID)
    expectErrorMatch(function()
        map:SetAsync(string.rep("k", 129), 1, 60)
    end, "^InvalidParameter: The provided key is not valid%." .. REQUEST_ID)
    expectOk(function()
        map:SetAsync(string.rep("k", 128), 1, 60)
        map:SetAsync("float", 1, 1.5)
    end)
    expectError(function()
        map:SetAsync(nil, 1, 60)
    end, "Argument 1 missing or nil")
    expectError(function()
        map:SetAsync("k", nil, 60)
    end, "Argument 2 missing or nil")
    expectError(function()
        map:SetAsync("k", 1, nil)
    end, "Argument 3 missing or nil")
    expectError(function()
        map:SetAsync("k", 1, "x")
    end, "Unable to cast string to int64")
    expectErrorMatch(function()
        map:SetAsync("k", 1, -1)
    end, "^InvalidParameter: The field expires must be between 0 and 3888000000%." .. REQUEST_ID)
    expectError(function()
        map:SetAsync("k", 1, 3888001)
    end, "InvalidExpirationTime: The field 'expiration' time must be between 0 and 3,888,000.")

    for _, value in {workspace, Vector3.zero, print, "\255", {a = workspace}} do
        expectError(function()
            map:SetAsync("k", value, 60)
        end, "InvalidRequest: Unable to convert value to json.")
    end

    local cyclic = {}
    cyclic.self = cyclic
    expectError(function()
        map:SetAsync("k", cyclic, 60)
    end, "tables cannot be cyclic")
    expectError(function()
        map.GetAsync(nil, "k")
    end, "Expected ':' not '.' calling member function GetAsync")
end)

test("HashMap value size limit", function()
    local map = load().MemoryStoreService:GetHashMap("x")
    expectOk(function()
        map:SetAsync("k", string.rep("a", 32766), 60)
    end)
    expectErrorMatch(function()
        map:SetAsync("k", string.rep("a", 32767), 60)
    end, "^ItemValueSizeTooLarge: The item value size is too large%." .. REQUEST_ID)
end)

test("HashMap values round trip through JSON", function()
    local map = load().MemoryStoreService:GetHashMap("x")
    map:SetAsync("mixed", mixedTable(), 60)
    map:SetAsync("inf", math.huge, 60)
    map:SetAsync("buffer", buffer.fromstring("hi"), 60)
    expectEqual(map:GetAsync("mixed").a, nil, "mixed key dropped")
    expectEqual(map:GetAsync("inf"), math.huge)
    expectEqual(buffer.tostring(map:GetAsync("buffer")), "hi")
end)

test("HashMap UpdateAsync", function()
    local map = load().MemoryStoreService:GetHashMap("x")
    local seen = "unset"
    local result = table.pack(map:UpdateAsync("k", function(old)
        seen = old
        return 5
    end, 60))
    expectEqual(seen, nil)
    expectEqual(result.n, 1)
    expectEqual(result[1], 5)
    expectEqual(map:UpdateAsync("k", function(old)
        task.wait()
        return old + 1
    end, 60), 6, "transforms may yield")
    expectEqual(count(map:UpdateAsync("k", function()
        return nil
    end, 60)), 0, "cancel returns nothing")
    expectError(function()
        map:UpdateAsync("k", function()
            error("boom")
        end, 60)
    end, "TransformCallbackFailed: Failed to invoke transformation function.")
    expectError(function()
        map:UpdateAsync("k", function()
            return workspace
        end, 60)
    end, "InvalidRequest: Unable to convert value to json.")
    expectError(function()
        map:UpdateAsync("k", nil, 60)
    end, "Argument 2 missing or nil")
    expectError(function()
        map:UpdateAsync("k", 5, 60)
    end, "Unable to cast double to Function")
end)

test("HashMap ListItemsAsync", function()
    local map = load().MemoryStoreService:GetHashMap("x")
    for i = 1, 5 do
        map:SetAsync(`k{i}`, i, 60)
    end

    local pages = map:ListItemsAsync(2)
    local keys = {}
    while true do
        for _, item in pages:GetCurrentPage() do
            table.insert(keys, item.key)
            expectEqual(item.value, tonumber(string.sub(item.key, 2)))
        end
        if pages.IsFinished then
            break
        end
        pages:AdvanceToNextPageAsync()
    end

    table.sort(keys)
    expectEqual(table.concat(keys, ","), "k1,k2,k3,k4,k5")
    expectError(function()
        map:ListItemsAsync(0)
    end, "InvalidExpirationTime: The field 'expiration' time must be between 0 and 3,888,000.")
    expectErrorMatch(function()
        map:ListItemsAsync(201)
    end, "^InvalidParameter: The field count must be between 1 and 200%." .. REQUEST_ID)
end)

test("HashMap items expire", function()
    local map = load().MemoryStoreService:GetHashMap("x")
    map:SetAsync("k", 1, 1)
    map:SetAsync("zero", 1, 0)
    expectEqual(map:GetAsync("k"), 1)
    expectEqual(count(map:GetAsync("zero")), 0, "zero expiration")
    task.wait(1.1)
    expectEqual(count(map:GetAsync("k")), 0, "expired")
end)

test("SortedMap set, get and remove", function()
    local map = load().MemoryStoreService:GetSortedMap("x")
    expectEqual(map:SetAsync("b", "vb", 60, 10), false)
    expectEqual(map:SetAsync("b", "vb2", 60, 10), true)
    local value, sortKey = map:GetAsync("b")
    expectEqual(value, "vb2")
    expectEqual(sortKey, 10)
    expectEqual(count(map:GetAsync("missing")), 2, "missing returns nil, nil")
    map:SetAsync("a", "va", 60)
    expectEqual(select(2, map:GetAsync("a")), nil, "no sort key")
    expectEqual(map:GetSizeAsync(), 2)
    expectEqual(count(map:RemoveAsync("a")), 0)
    expectEqual(map:GetSizeAsync(), 1)
end)

test("SortedMap sort key conversion and errors", function()
    local map = load().MemoryStoreService:GetSortedMap("x")
    map:SetAsync("g", 1, 60, true)
    expectEqual(select(2, map:GetAsync("g")), 1, "true becomes 1")
    map:SetAsync("g", 1, 60, false)
    expectEqual(select(2, map:GetAsync("g")), 0, "false becomes 0")
    map:SetAsync("g", 1, 60, 0 / 0)
    expectEqual(select(2, map:GetAsync("g")), 0, "NaN becomes 0")
    map:SetAsync("g", 1, 60, "")
    expectEqual(select(2, map:GetAsync("g")), nil, "empty string is no sort key")
    expectOk(function()
        map:SetAsync("g", 1, 60, string.rep("s", 128))
    end)
    expectErrorMatch(function()
        map:SetAsync("g", 1, 60, string.rep("s", 129))
    end, "^InvalidParameter: The provided parameter is not valid%." .. REQUEST_ID)
    expectError(function()
        map:SetAsync("g", 1, 60, {})
    end, "InvalidRequest: Unable to convert sortKey to a valid number or string.")
end)

test("SortedMap GetRangeAsync order and bounds", function()
    local map = load().MemoryStoreService:GetSortedMap("x")
    map:SetAsync("b", "vb", 60, 10)
    map:SetAsync("a", "va", 60)
    map:SetAsync("c", "vc", 60, "str")
    map:SetAsync("d", "vd", 60, 5)
    map:SetAsync("e", "ve", 60, 10)
    map:SetAsync("f", "vf", 60, "abc")

    local function keys(...)
        local parts = {}
        for _, item in map:GetRangeAsync(...) do
            table.insert(parts, item.key)
        end
        return table.concat(parts, ",")
    end

    local ascending = Enum.SortDirection.Ascending
    expectEqual(keys(ascending, 10), "d,b,e,f,c,a", "numbers, strings, then no sort key")
    expectEqual(keys(Enum.SortDirection.Descending, 10), "a,c,f,e,b,d")
    expectEqual(keys(ascending, 2), "d,b")
    expectEqual(keys(ascending, 10, {sortKey = 5}), "b,e,f,c,a")
    expectEqual(keys(ascending, 10, {key = "b"}), "", "key only bound is in the no sort key group")
    expectEqual(keys(ascending, 10, {key = "0"}), "a")
    expectEqual(keys(ascending, 10, {sortKey = 10, key = "b"}), "e,f,c,a")
    expectEqual(keys(ascending, 10, nil, {sortKey = 10}), "d")
    expectEqual(keys(ascending, 10, nil, {key = "c"}), "d,b,e,f,c,a")
    expectEqual(keys(ascending, 10, nil, {sortKey = "abc"}), "d,b,e")
    expectEqual(keys(ascending, 10, {key = 5}), "d,b,e,f,c,a", "a key that is not a string is ignored")
    expectEqual(keys(1, 10), "a,c,f,e,b,d", "number direction")

    local items = map:GetRangeAsync(ascending, 1)
    expectEqual(items[1].value, "vd")
    expectEqual(items[1].sortKey, 5)
end)

test("SortedMap GetRangeAsync errors", function()
    local map = load().MemoryStoreService:GetSortedMap("x")
    local ascending = Enum.SortDirection.Ascending
    expectErrorMatch(function()
        map:GetRangeAsync(ascending, 0)
    end, "^InvalidRequest: Invalid value for max number of items to get%." .. REQUEST_ID)
    expectErrorMatch(function()
        map:GetRangeAsync(ascending, 201)
    end, "^InvalidRequest: Invalid value for max number of items to get%." .. REQUEST_ID)
    expectError(function()
        map:GetRangeAsync(ascending, 10, 5)
    end, "InternalError: Unknown Error.")
    expectError(function()
        map:GetRangeAsync(nil, 10)
    end, "Argument 1 missing or nil")
end)

test("SortedMap UpdateAsync", function()
    local map = load().MemoryStoreService:GetSortedMap("x")
    map:SetAsync("b", "vb", 60, 10)
    local seen
    local result = table.pack(map:UpdateAsync("b", function(value, sortKey)
        seen = {value, sortKey}
        return "new", 99
    end, 60))
    expectEqual(result.n, 2)
    expectEqual(result[1], "new")
    expectEqual(result[2], 99)
    expectEqual(seen[1], "vb")
    expectEqual(seen[2], 10)

    expectEqual(count(map:UpdateAsync("b", function()
        return nil
    end, 60)), 2, "cancel returns nil, nil")
    map:UpdateAsync("b", function()
        return "x"
    end, 60)
    expectEqual(select(2, map:GetAsync("b")), nil, "no sort key clears it")

    local args
    map:UpdateAsync("new", function(...)
        args = table.pack(...)
        return 1, "s"
    end, 60)
    expectEqual(args.n, 2)
    expectEqual(args[1], nil)
    expectError(function()
        map:UpdateAsync("b", function()
            error("x")
        end, 60)
    end, "TransformCallbackFailed: Failed to invoke transformation function.")
    expectError(function()
        map:UpdateAsync("b", function()
            return 1, {}
        end, 60)
    end, "InvalidRequest: Unable to convert sortKey to a valid number or string.")
end)

test("Queue priority, reads and sizes", function()
    local queue = load().MemoryStoreService:GetQueue("x", 1)
    expectEqual(count(queue:AddAsync("a", 60)), 0)
    queue:AddAsync("p", 60, 10)
    queue:AddAsync("b", 60)
    queue:AddAsync("n", 60, -1)
    expectEqual(queue:GetSizeAsync(), 4)

    local items, id = queue:ReadAsync(2, false, 0)
    expectEqual(table.concat(items, ","), "p,a")
    expect(string.match(id, "^%x+$") ~= nil and #id == 32, `read id {id}`)
    expectEqual(queue:GetSizeAsync(true), 2, "exclude invisible")
    expectEqual(queue:GetSizeAsync(false), 4, "include invisible")
    expectEqual(count(queue:ReadAsync(5, true, 0)), 0, "all or nothing")
    expectEqual(table.concat((queue:ReadAsync(5, false, 0)), ","), "b,n")
    expectEqual(count(queue:ReadAsync(1, false, 0)), 0, "empty read")

    queue:RemoveAsync(id)
    expectEqual(queue:GetSizeAsync(), 2, "removed read items")
end)

test("Queue invisibility timeout and waiting", function()
    local queue = load().MemoryStoreService:GetQueue("x", 1)
    queue:AddAsync("x", 60)
    queue:ReadAsync(1, false, 0)

    local started = os.clock()
    local items, id = queue:ReadAsync(1, false, 5)
    local waited = os.clock() - started
    expectEqual(items[1], "x", "visible again")
    expect(waited >= 1.9 and waited < 2.6, `polls every two seconds ({waited})`)

    started = os.clock()
    expectEqual(count(queue:ReadAsync(1, false, 0.5)), 0, "times out")
    expect(os.clock() - started >= 0.45, "waited for the timeout")

    queue:RemoveAsync(id)
    expectEqual(queue:GetSizeAsync(), 0)
end)

test("Queue argument errors", function()
    local queue = load().MemoryStoreService:GetQueue("x")
    expectErrorMatch(function()
        queue:ReadAsync(0)
    end, "^InvalidParameter: The field count must be between 1 and 100%." .. REQUEST_ID)
    expectErrorMatch(function()
        queue:ReadAsync(101)
    end, "^InvalidParameter: The field count must be between 1 and 100%." .. REQUEST_ID)
    expectError(function()
        queue:ReadAsync(nil)
    end, "Argument 1 missing or nil")
    expectError(function()
        queue:AddAsync("x", nil)
    end, "Argument 2 missing or nil")
    expectError(function()
        queue:AddAsync("x", 3888001)
    end, "InvalidExpirationTime: The field 'expiration' time must be between 0 and 3,888,000.")
    expectErrorMatch(function()
        queue:AddAsync("x", -1)
    end, "^InvalidParameter: The field expires must be between 0 and 3888000000%." .. REQUEST_ID)
    expectError(function()
        queue:AddAsync("x", 60, "high")
    end, "Unable to cast string to double")
    expectError(function()
        queue:AddAsync(nil, 60)
    end, "Argument 1 missing or nil")
    expectError(function()
        queue:AddAsync(workspace, 60)
    end, "InvalidRequest: Unable to convert value to json.")
    expectErrorMatch(function()
        queue:AddAsync(string.rep("a", 32767), 60)
    end, "^ItemValueSizeTooLarge: The item value size is too large%." .. REQUEST_ID)
    expectOk(function()
        queue:RemoveAsync("garbage")
    end)
    expectError(function()
        queue:RemoveAsync(nil)
    end, "Argument 1 missing or nil")
    expectErrorMatch(function()
        queue:RemoveAsync("")
    end, "^InvalidParameter: The id field is required%." .. REQUEST_ID)
end)

test("Queue items expire", function()
    local queue = load().MemoryStoreService:GetQueue("x")
    queue:AddAsync("x", 1)
    expectEqual(queue:GetSizeAsync(), 1)
    task.wait(1.1)
    expectEqual(queue:GetSizeAsync(), 0)
end)

test("MemoryStore request unit limit", function()
    local Mock = load()
    Mock.Config.ConcurrentUsers = 0
    local map = Mock.MemoryStoreService:GetHashMap("units")
    local requests, errorMessage = 0, nil
    for i = 1, 1100 do
        local success, result = pcall(map.GetAsync, map, `k{i % 300}`)
        if not success then
            errorMessage = result
            break
        end
        requests += 1
    end

    expect(requests >= 980 and requests <= 1060, `requests {requests}`)
    expectEqual(errorMessage, "RequestThrottled: Recent MemoryStores requests hit one or more limits.")
end)

test("MemoryStore memory quota", function()
    local Mock = load()
    Mock.Config.ConcurrentUsers = 0
    local map = Mock.MemoryStoreService:GetHashMap("memory")
    map:SetAsync("a", string.rep("x", 30000), 60)
    map:SetAsync("b", string.rep("x", 30000), 60)
    expectErrorMatch(function()
        map:SetAsync("c", string.rep("x", 30000), 60)
    end, "^TotalMemoryOverLimit: Exceeds universe%-level memory quota%." .. REQUEST_ID)
    expectOk(function()
        map:SetAsync("a", "small", 60)
    end)
    map:RemoveAsync("b")
    expectOk(function()
        map:SetAsync("c", string.rep("x", 30000), 60)
    end)

    map:RemoveAsync("c")
    map:SetAsync("short", string.rep("x", 30000), 1)
    task.wait(1.1)
    expectOk(function()
        map:SetAsync("d", string.rep("x", 30000), 60)
    end)
end)

test("SortedMap transform result size limit", function()
    local map = load().MemoryStoreService:GetSortedMap("x")
    expectErrorMatch(function()
        map:UpdateAsync("k", function()
            return string.rep("a", 40000)
        end, 60)
    end, "^ItemValueSizeTooLarge: The item value size is too large%." .. REQUEST_ID)
end)

-- exit
print(`{passed} passed, {failed} failed`)
process.exit(if failed > 0 then 1 else 0)