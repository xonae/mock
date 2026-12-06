--!strict
--!optimize 2
-- xonae

-- constants
local TYPE_NAMES: {[string]: string} = table.freeze({
    boolean = "bool",
    number = "double",
    ["function"] = "Function",
    CFrame = "CoordinateFrame",
    EnumItem = "token",
})

-- functions

--[[
    Returns the engine name for the type of `value`, as cast errors and data store errors show it.
    A table is an Array if it is empty or has a first item. Other tables are a Dictionary.
]]
local function getTypeName(value: unknown): string
    local valueType = typeof(value)
    if valueType == "table" then
        local t = value :: {[unknown]: unknown}
        
        return if #t > 0 or next(t) == nil then "Array" else "Dictionary"
    end

    return TYPE_NAMES[valueType] or valueType
end

-- export
return getTypeName