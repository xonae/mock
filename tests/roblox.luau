--!optimize 2
-- xonae

--[[
    Loads the mock package under lute with a small copy of the Roblox APIs that the package uses.
    Each call to `Roblox.loadMock` loads the package again with fresh state.
]]

local Roblox = {}

-- dependencies
local fs = require("@lute/fs")
local luau = require("@lute/luau")
local task = require("@lute/task")

-- constants
local SOURCE_FOLDER = "src"
local MAX_JSON_DEPTH = 190
local BASE64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- variables
local robloxTypes = setmetatable({}, {__mode = "k"})
local clockOffset = os.time() * 1000 - os.clock() * 1000

Roblox.warnings = {}

-- functions

--[[
    Returns the Roblox type of `value`. Shim objects report their Roblox type.
]]
local function typeOf(value)
    return robloxTypes[value] or typeof(value)
end

--[[
    Marks `object` with the Roblox type `typeName` and returns it.
]]
local function mark(object, typeName)
    robloxTypes[object] = typeName
    return object
end

--[[
    Encodes `text` in base64.
]]
local function toBase64(text)
    local out = {}
    for i = 1, #text, 3 do
        local a, b, c = string.byte(text, i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local chars = {}
        for j = 3, 0, -1 do
            local index = (n // (64 ^ j)) % 64
            table.insert(chars, string.sub(BASE64, index + 1, index + 1))
        end

        if b == nil then
            chars[3], chars[4] = "=", "="
        elseif c == nil then
            chars[4] = "="
        end

        table.insert(out, table.concat(chars))
    end

    return table.concat(out)
end

--[[
    Decodes base64 `text`.
]]
local function fromBase64(text)
    local out = {}
    local bits, count = 0, 0
    for i = 1, #text do
        local char = string.sub(text, i, i)
        if char == "=" then
            break
        end

        bits = bits * 64 + (string.find(BASE64, char, 1, true) - 1)
        count += 6
        if count >= 8 then
            count -= 8
            table.insert(out, string.char((bits // (2 ^ count)) % 256))
        end
    end

    return table.concat(out)
end

--[[
    Encodes `text` as a JSON string, as HttpService does.
]]
local function encodeString(text)
    local escaped = string.gsub(text, '[%c"\\]', function(char)
        if char == '"' then
            return '\\"'
        elseif char == "\\" then
            return "\\\\"
        elseif char == "\n" then
            return "\\n"
        elseif char == "\r" then
            return "\\r"
        elseif char == "\t" then
            return "\\t"
        elseif char == "\b" then
            return "\\b"
        elseif char == "\f" then
            return "\\f"
        end

        return string.format("\\u%04x", string.byte(char))
    end)

    return `"{escaped}"`
end

local encodeValue

--[[
    Encodes a table key as HttpService does. Numbers lose their fraction. Booleans throw.
]]
local function encodeKey(key)
    local keyType = typeOf(key)
    if keyType == "string" then
        return encodeString(key)
    elseif keyType == "number" then
        local whole = if key >= 0 then math.floor(key) else math.ceil(key)
        return encodeString(string.format("%d", whole))
    elseif keyType == "boolean" then
        error("Invalid table key type used", 0)
    end

    return encodeString(`<{keyType}> ({tostring(key)})`)
end

--[[
    Encodes `value` as JSON, as HttpService:JSONEncode does.
]]
function encodeValue(value, depth, visiting)
    local valueType = typeOf(value)
    if value == nil then
        return "null"
    elseif valueType == "boolean" then
        return tostring(value)
    elseif valueType == "number" then
        if value ~= value then
            return '{"m":null,"t":"numeric","v":"nan"}'
        elseif value == math.huge then
            return '{"m":null,"t":"numeric","v":"inf"}'
        elseif value == -math.huge then
            return '{"m":null,"t":"numeric","v":"-inf"}'
        elseif value == math.floor(value) and math.abs(value) < 2 ^ 53 then
            return string.format("%d", value)
        end

        return tostring(value)
    elseif valueType == "string" then
        return encodeString(value)
    elseif valueType == "buffer" then
        return `\{"m":null,"t":"buffer","base64":"{toBase64(buffer.tostring(value))}"\}`
    elseif valueType ~= "table" then
        return "null"
    end

    if visiting[value] then
        error("tables cannot be cyclic", 0)
    end

    if depth > MAX_JSON_DEPTH then
        error("Max lua stack size reached", 0)
    end

    visiting[value] = true

    local parts = {}
    local length = #value
    local result
    if length > 0 or next(value) == nil then
        for i = 1, length do
            parts[i] = encodeValue(value[i], depth + 1, visiting)
        end

        result = `[{table.concat(parts, ",")}]`
    else
        for key, item in value do
            table.insert(parts, `{encodeKey(key)}:{encodeValue(item, depth + 1, visiting)}`)
        end

        result = `\{{table.concat(parts, ",")}\}`
    end

    visiting[value] = nil
    return result
end

--[[
    Decodes JSON `text`, as HttpService:JSONDecode does. Tagged numbers and buffers are restored.
]]
local function decode(text)
    local position = 1

    local function skip()
        position = string.find(text, "[^ \t\r\n]", position) or #text + 1
    end

    local parseValue

    local function parseString()
        position += 1
        local parts = {}
        while true do
            local char = string.sub(text, position, position)
            if char == '"' then
                position += 1
                return table.concat(parts)
            elseif char == "\\" then
                local nextChar = string.sub(text, position + 1, position + 1)
                local map = {n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\", ["/"] = "/"}
                if nextChar == "u" then
                    table.insert(parts, utf8.char(tonumber(string.sub(text, position + 2, position + 5), 16)))
                    position += 6
                else
                    table.insert(parts, map[nextChar])
                    position += 2
                end
            else
                table.insert(parts, char)
                position += 1
            end
        end
    end

    function parseValue()
        skip()
        local char = string.sub(text, position, position)
        if char == "{" then
            position += 1
            local object = {}
            skip()
            if string.sub(text, position, position) == "}" then
                position += 1
                return object
            end

            while true do
                skip()
                local key = parseString()
                skip()
                position += 1
                object[key] = parseValue()
                skip()
                local separator = string.sub(text, position, position)
                position += 1
                if separator == "}" then
                    break
                end
            end

            if object.t == "numeric" and object.v ~= nil then
                return if object.v == "nan" then 0 / 0 elseif object.v == "inf" then math.huge else -math.huge
            elseif object.t == "buffer" and object.base64 ~= nil then
                return buffer.fromstring(fromBase64(object.base64))
            end

            return object
        elseif char == "[" then
            position += 1
            local array = {}
            local index = 0
            skip()
            if string.sub(text, position, position) == "]" then
                position += 1
                return array
            end

            while true do
                index += 1
                array[index] = parseValue()
                skip()
                local separator = string.sub(text, position, position)
                position += 1
                if separator == "]" then
                    break
                end
            end

            return array
        elseif char == '"' then
            return parseString()
        elseif string.sub(text, position, position + 3) == "true" then
            position += 4
            return true
        elseif string.sub(text, position, position + 4) == "false" then
            position += 5
            return false
        elseif string.sub(text, position, position + 3) == "null" then
            position += 4
            return nil
        end

        local numberText = string.match(text, "^-?[%d%.eE+-]+", position)
        position += #numberText
        return tonumber(numberText)
    end

    return parseValue()
end

--[[
    Creates a shim Instance of `className` with `properties`.
]]
local function newInstance(className, properties)
    local object = properties or {}
    object.ClassName = className
    object.Name = className
    object.IsA = function(_, name)
        return name == className or name == "Instance"
    end

    return mark(object, "Instance")
end

--[[
    Creates a shim Enum called `name` with `items`, a map of item names to values.
]]
local function newEnum(name, items)
    local enum = setmetatable({}, {
        __tostring = function()
            return name
        end,
    })

    local byValue, byName = {}, {}
    for itemName, value in items do
        local item = setmetatable({Name = itemName, Value = value, EnumType = enum}, {
            __tostring = function()
                return `Enum.{name}.{itemName}`
            end,
        })

        mark(item, "EnumItem")
        enum[itemName] = item
        byValue[value] = item
        byName[itemName] = item
    end

    function enum.FromValue(_, value)
        return byValue[value]
    end

    function enum.FromName(_, itemName)
        return byName[itemName]
    end

    return mark(enum, "Enum")
end

--[[
    Creates a shim Vector3.
]]
local function newVector3(x, y, z)
    return mark(setmetatable({X = x, Y = y, Z = z}, {
        __tostring = function()
            return `{x}, {y}, {z}`
        end,
    }), "Vector3")
end

--[[
    Creates the options Instance that matches `className`.
]]
local function newOptions(className)
    if className == "DataStoreOptions" then
        return newInstance(className, {AllScopes = false, SetExperimentalFeatures = function() end})
    elseif className == "DataStoreGetOptions" then
        return newInstance(className, {UseCache = true})
    elseif className == "DataStoreSetOptions" or className == "DataStoreIncrementOptions" then
        local metadata = {}
        return newInstance(className, {
            SetMetadata = function(_, attributes)
                metadata = table.clone(attributes)
            end,
            GetMetadata = function()
                return table.clone(metadata)
            end,
        })
    end

    return newInstance(className)
end

-- api

Roblox.typeof = typeOf

Roblox.Enum = {
    SortDirection = newEnum("SortDirection", {Ascending = 0, Descending = 1}),
    KeyCode = newEnum("KeyCode", {A = 97}),
    DataStoreRequestType = newEnum("DataStoreRequestType", {
        GetAsync = 0,
        SetIncrementAsync = 1,
        UpdateAsync = 2,
        GetSortedAsync = 3,
        SetIncrementSortedAsync = 4,
        OnUpdate = 5,
        ListAsync = 6,
        GetVersionAsync = 7,
        RemoveVersionAsync = 8,
        StandardRead = 9,
        StandardWrite = 10,
        StandardList = 11,
        StandardRemove = 12,
        OrderedRead = 13,
        OrderedWrite = 14,
        OrderedList = 15,
        OrderedRemove = 16,
    }),
}

Roblox.Instance = {
    new = newOptions,
}

Roblox.Vector3 = {
    new = newVector3,
    zero = newVector3(0, 0, 0),
}

Roblox.CFrame = {
    new = function()
        return mark({}, "CFrame")
    end,
}

Roblox.Color3 = {
    new = function()
        return mark({}, "Color3")
    end,
}

Roblox.NumberRange = {
    new = function(min, max)
        return mark({Min = min, Max = max or min}, "NumberRange")
    end,
}

Roblox.workspace = newInstance("Workspace")

Roblox.HttpService = {
    JSONEncode = function(_, value)
        return encodeValue(value, 0, {})
    end,

    JSONDecode = function(_, text)
        return decode(text)
    end,
}

--[[
    Returns the current Unix time in milliseconds.
]]
function Roblox.now()
    return clockOffset + os.clock() * 1000
end

local services = {
    HttpService = Roblox.HttpService,
    Players = {
        GetPlayers = function()
            return {}
        end,
    },
}

local game = {
    GetService = function(_, name)
        return services[name]
    end,
}

local globals = {
    game = game,
    workspace = Roblox.workspace,
    typeof = typeOf,
    task = task,
    Enum = Roblox.Enum,
    Instance = Roblox.Instance,
    Vector3 = Roblox.Vector3,
    NumberRange = Roblox.NumberRange,
    DateTime = {
        now = function()
            return {UnixTimestampMillis = math.floor(Roblox.now())}
        end,
    },
    Random = {
        new = function()
            return {
                NextNumber = function(_, min, max)
                    return min + math.random() * (max - min)
                end,
                NextInteger = function(_, min, max)
                    return math.random(min, max)
                end,
            }
        end,
    },
    warn = function(...)
        table.insert(Roblox.warnings, table.concat({...}, " "))
    end,
}

--[[
    Fills `object` with an object for each module and folder in `folderPath`, as Rojo does.
    A folder with an init.luau file becomes a module. `sources` maps each module to its file.
]]
local function addChildren(object, folderPath, sources)
    local children = {}
    setmetatable(object, {__index = children})

    for _, entry in fs.listdir(folderPath) do
        local path = `{folderPath}/{entry.name}`
        if entry.type == "dir" then
            local child = {Name = entry.name, Parent = object}
            if fs.exists(`{path}/init.luau`) then
                sources[child] = `{path}/init.luau`
            end

            addChildren(child, path, sources)
            children[entry.name] = child
            continue
        end

        local name = string.match(entry.name, "^(.+)%.luau$")
        if name ~= nil and name ~= "init" then
            local child = {Name = name, Parent = object}
            sources[child] = path
            children[name] = child
        end
    end
end

--[[
    Loads the mock package from the source folder with fresh state and returns it.
]]
function Roblox.loadMock()
    local cache = {}
    local sources = {}
    local root = {Name = "Mock"}
    sources[root] = `{SOURCE_FOLDER}/init.luau`
    addChildren(root, SOURCE_FOLDER, sources)

    local function requireModule(object)
        local cached = cache[object]
        if cached ~= nil then
            return cached
        end

        local path = sources[object]
        if path == nil then
            error(`{object.Name} is not a ModuleScript`, 2)
        end

        local handle = fs.open(path, "r")
        local source = fs.read(handle)
        fs.close(handle)

        local env = setmetatable({script = object, require = requireModule}, {
            __index = function(_, key)
                local value = globals[key]
                if value ~= nil then
                    return value
                end

                return _G[key]
            end,
        })

        local result = luau.load(luau.compile(source), `@{path}`, env)()
        cache[object] = result
        return result
    end

    return requireModule(root)
end

-- export
return Roblox