--!strict
--!optimize 2
-- xonae

--[[
    Throws the live error if the caller uses `.` and not `:` to call `method` on `object`.
]]
local function checkSelf(self: unknown, object: unknown, method: string)
    if self ~= object then
        error(`Expected ':' not '.' calling member function {method}`, 0)
    end
end

-- export
return checkSelf