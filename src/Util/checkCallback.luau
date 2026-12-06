--!strict
--!optimize 2
-- xonae

-- dependencies
local getTypeName = require(script.Parent.getTypeName)

-- types
export type Callback = (...any) -> ...any

-- functions

--[[
    Returns argument `index` as a function. Throws the live error if it is not a function.
]]
local function checkCallback(callback: unknown, index: number): Callback
    if callback == nil then
        error(`Argument {index} missing or nil`, 0)
    end

    if typeof(callback) ~= "function" then
        error(`Unable to cast {getTypeName(callback)} to Function`, 0)
    end

    return callback :: Callback
end

-- export
return checkCallback