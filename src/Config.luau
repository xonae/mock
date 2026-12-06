--!strict
--!optimize 2
-- xonae

-- types
export type Config = {
    ConcurrentUsers: number?,
    LifetimeUsers: number?,
    ServerUsers: number?,
    ServerCount: number?,
    Latency: (NumberRange | number)?,
}

-- variables
local Config: Config = {}

-- export
return Config