--!strict
--!optimize 2
-- xonae

-- functions

--[[
    Returns true if `value` holds only types in `allowed` and only valid UTF-8 strings.
    Table keys that are strings must also be valid UTF-8.
    A table that holds itself passes here. `HttpService:JSONEncode` throws for it later.
]]
local function isSerialisable(value: unknown, allowed: {[string]: boolean}, visited: {[unknown]: true?}?): boolean
    local valueType = typeof(value)
    if valueType == "string" then
        return utf8.len(value :: string) ~= nil
    end

    if valueType ~= "table" then
        return allowed[valueType] == true
    end

    local seen = visited or {}
    if seen[value] then
        return true
    end

    seen[value] = true

    for k, v in value :: {[unknown]: unknown} do
        if typeof(k) == "string" and utf8.len(k) == nil then
            return false
        end

        if not isSerialisable(v, allowed, seen) then
            return false
        end
    end

    return true
end

-- export
return isSerialisable