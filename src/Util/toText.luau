--!strict
--!optimize 2
-- xonae

--[[
    Converts argument `index` to a string, as the engine does for string arguments.
    Throws the live error if the argument is nil.
]]
local function toText(value: unknown, index: number): string
    if value == nil then
        error(`Argument {index} missing or nil`, 0)
    end

    return tostring(value)
end

-- export
return toText