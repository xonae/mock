--!strict
--!optimize 2
-- xonae

local Bucket = {}

-- types
export type Bucket = {
    Tokens: number?,
    Updated: number,
    GetLimit: () -> number,
}

-- functions

--[[
    Adds the tokens that `bucket` earned since its last update. Returns the new total.
    A bucket earns its full limit over one minute. It never holds more than its limit.
    A new bucket fills to its limit the first time it is used.
]]
local function refill(bucket: Bucket): number
    local limit = bucket.GetLimit()
    local now = os.clock()
    local tokens = bucket.Tokens
    local newTokens = if tokens == nil then limit else math.min(limit, tokens + (now - bucket.Updated) * limit / 60)
    bucket.Tokens = newTokens
    bucket.Updated = now

    return newTokens
end

-- api

--[[
    Creates a Bucket. `getLimit` returns the number of tokens per minute.
]]
function Bucket.new(getLimit: () -> number): Bucket
    return {
        Tokens = nil,
        Updated = os.clock(),
        GetLimit = getLimit,
    }
end

--[[
    Returns the number of tokens in `bucket`.
]]
function Bucket.Get(bucket: Bucket): number
    return refill(bucket)
end

--[[
    Removes `amount` tokens from `bucket`.
    Returns false and removes nothing if `bucket` does not have enough tokens.
]]
function Bucket.Take(bucket: Bucket, amount: number): boolean
    local tokens = refill(bucket)
    if tokens < amount then
        return false
    end

    bucket.Tokens = tokens - amount

    return true
end

-- export
return table.freeze(Bucket)