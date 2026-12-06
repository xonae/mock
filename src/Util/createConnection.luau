--!strict
--!optimize 2
-- xonae

-- types
export type Connection = {
    Connected: boolean,
    Disconnect: (self: Connection) -> (),
}

-- functions

--[[
    Creates a Connection that calls `onDisconnect` the first time it disconnects.
]]
local function createConnection(onDisconnect: () -> ()): Connection
    local connection: Connection
    connection = {
        Connected = true,

        Disconnect = function()
            if not connection.Connected then
                return
            end

            connection.Connected = false
            onDisconnect()
        end,
    }

    return connection
end

-- export
return createConnection