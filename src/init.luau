--!strict
--!optimize 2
-- xonae

--[[
    Mocks DataStoreService, MemoryStoreService and MessagingService for offline use.
]]

local Mock = {}

-- dependencies
local Config = require(script.Config)
local DataStoreService = require(script.DataStoreService)
local MemoryStoreService = require(script.MemoryStoreService)
local MessagingService = require(script.MessagingService)

-- api
Mock.Config = Config
Mock.DataStoreService = DataStoreService
Mock.MemoryStoreService = MemoryStoreService
Mock.MessagingService = MessagingService

-- export
return table.freeze(Mock)