--!strict
--!optimize 2
-- xonae

local MessagingService = {}

-- services
local HttpService = game:GetService("HttpService")

-- dependencies
local Bucket = require(script.Parent.Util.Bucket)
local Environment = require(script.Parent.Util.Environment)
local checkCallback = require(script.Parent.Util.checkCallback)
local checkSelf = require(script.Parent.Util.checkSelf)
local createConnection = require(script.Parent.Util.createConnection)
local isSerialisable = require(script.Parent.Util.isSerialisable)

-- types
type Connection = createConnection.Connection

type Subscription = {
    Callback: checkCallback.Callback,
    Connection: Connection,
}

-- constants
local MAX_TOPIC_LENGTH = 80
local MAX_STRING_SIZE = 1024
local MAX_ENCODED_STRING_SIZE = 1028
local MAX_ENCODED_SIZE = 940

local UTF8_ERROR = "MessagingService:PublishAsync(): Cannot publish message, can only accept valid UTF-8 characters."
local SIZE_ERROR = "MessagingService:PublishAsync(): Cannot publish, data exceeded 1kb"

local SUPPORTED_TYPES: {[string]: boolean} = table.freeze({
    ["nil"] = true,
    boolean = true,
    number = true,
    string = true,
    table = true,
    buffer = true,
})

-- variables
local subscriptions: {[string]: {Subscription}?} = {}
local topicBuckets: {[string]: Bucket.Bucket?} = {}
local subscriptionCount = 0

local publishBucket = Bucket.new(function()
    return 600 + 240 * Environment.GetServerUsers()
end)

local subscribeBucket = Bucket.new(function()
    return 240
end)

local receiveBucket = Bucket.new(function()
    return 400 + 200 * Environment.GetServerCount()
end)

-- functions

--[[
    Converts `topic` to a topic name. Throws the live error if the name is not valid.
]]
local function toTopic(topic: unknown): string
    local name = tostring(topic)
    if name == "" then
        error("MessagingService: Topic names cannot be empty.", 0)
    end

    if #name > MAX_TOPIC_LENGTH then
        error("MessagingService: Topic names cannot be more than 80 characters.", 0)
    end

    return name
end

--[[
    Encodes `message` as JSON. Throws the live error if MessagingService can not send it.
]]
local function encode(message: unknown): string
    if not isSerialisable(message, SUPPORTED_TYPES) then
        error(UTF8_ERROR, 0)
    end

    local success, result = pcall(HttpService.JSONEncode, HttpService, message)
    if not success then
        error(result, 0)
    end

    if typeof(message) ~= "string" then
        if #result > MAX_ENCODED_SIZE then
            error(SIZE_ERROR, 0)
        end

        return result
    end

    if #message > MAX_STRING_SIZE then
        error(SIZE_ERROR, 0)
    end

    if #result > MAX_ENCODED_STRING_SIZE then
        error("The message is too long.", 0)
    end

    return result
end

--[[
    Sends the `encoded` message to each subscription on `topic`.
    Drops the message if the experience or the topic is at its receive limit.
]]
local function deliver(topic: string, encoded: string)
    local list = subscriptions[topic]
    local topicBucket = topicBuckets[topic]
    if list == nil or topicBucket == nil then
        return
    end

    if not Bucket.Take(receiveBucket, 1) or not Bucket.Take(topicBucket, 1) then
        return
    end

    local sent = DateTime.now().UnixTimestampMillis / 1000

    for _, subscription in list do
        task.defer(function()
            if not subscription.Connection.Connected then
                return
            end

            subscription.Callback({
                Data = HttpService:JSONDecode(encoded),
                Sent = sent,
            })
        end)
    end
end

--[[
    Removes `subscription` from `topic`.
]]
local function unsubscribe(topic: string, subscription: Subscription)
    local list = subscriptions[topic]
    if list == nil then
        return
    end

    local index = table.find(list, subscription)
    if index == nil then
        return
    end

    table.remove(list, index)
    subscriptionCount -= 1

    if #list > 0 then
        return
    end

    subscriptions[topic] = nil
    topicBuckets[topic] = nil
end

-- api

--[[
    Sends `message` to every subscription on `topic`.
]]
function MessagingService.PublishAsync(self: unknown, topic: unknown, message: unknown)
    checkSelf(self, MessagingService, "PublishAsync")

    if topic == nil then
        error("Argument 1 missing or nil", 0)
    end

    local name = toTopic(topic)
    local encoded = encode(message)

    if not Bucket.Take(publishBucket, 1) then
        error("MessagingService:PublishAsync(): Too many publish requests, please retry later.", 0)
    end

    Environment.WaitAsync()
    deliver(name, encoded)
end

--[[
    Calls `callback` for each message on `topic`. Returns a Connection for the subscription.
]]
function MessagingService.SubscribeAsync(self: unknown, topic: unknown, callback: unknown): Connection
    checkSelf(self, MessagingService, "SubscribeAsync")

    if topic == nil then
        error("Argument 1 missing or nil", 0)
    end

    local listener = checkCallback(callback, 2)
    local name = toTopic(topic)

    if not Bucket.Take(subscribeBucket, 1) then
        error("MessagingService:SubscribeAsync(): Too many subscribe requests, please retry later.", 0)
    end

    if subscriptionCount >= 20 + 8 * Environment.GetServerUsers() then
        error("MessagingService:SubscribeAsync(): Too many subscriptions based on the current players.", 0)
    end

    local subscription: Subscription
    subscription = {
        Callback = listener,
        Connection = createConnection(function()
            unsubscribe(name, subscription)
        end),
    }

    local list = subscriptions[name] or {}
    subscriptions[name] = list

    if topicBuckets[name] == nil then
        topicBuckets[name] = Bucket.new(function()
            return 40 + 80 * Environment.GetServerCount()
        end)
    end

    table.insert(list, subscription)
    subscriptionCount += 1

    Environment.WaitAsync()
    return subscription.Connection
end

-- export
return (table.freeze(MessagingService) :: any) :: MessagingService