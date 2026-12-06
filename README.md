# Mock

Mock provides 1:1 mock functionality for DataStore, MemoryStore, and MessagingService so that they can be safely used offline.

The mocks keep their data in memory on the current server. They copy the live services as closely as possible. Return values, error codes and messages, the warnings that DataStoreService prints, rate limits, request queues, quotas, and value limits.

## Usage

```luau
local Mock = require(path.to.Mock)

local DataStoreService = Mock.DataStoreService
local MemoryStoreService = Mock.MemoryStoreService
local MessagingService = Mock.MessagingService

local store = DataStoreService:GetDataStore("PlayerData")
store:SetAsync("Player_1", {coins = 10})
```

Each mock has the type of the service it copies, so you can drop it in easily without any major code changes.

## Config

`Mock.Config` changes the numbers that the limits use. Every field is optional. Set a field to `nil` to go back to the default. The mocks read the fields on every request, so changes apply at once.

| Field | Default | Used for |
| --- | --- | --- |
| `ConcurrentUsers` | `1,000,000` | Experience level DataStore limits, MemoryStore request units and memory quota |
| `LifetimeUsers` | `1,000,000` | DataStore storage limit |
| `ServerUsers` | `#Players:GetPlayers()` | Server level DataStore budgets, MessagingService send and subscription limits |
| `ServerCount` | `64,000` | MessagingService receive limits |
| `Latency` | one frame | How long each request yields. A number is a fixed time in seconds. A `NumberRange` gives a random time in that range. |

```luau
Mock.Config.ServerUsers = 10
Mock.Config.Latency = NumberRange.new(0.05, 0.2)
```

## Known differences

- Data remains ephemeral in the current server. MessagingService only delivers to subscriptions on the same server.
- Mock objects are tables, not Instances. `typeof` returns `"table"` and Instance members such as `IsA` don't exist.
- OrderedDataStore entries with equal values come back sorted by key. Live sorts them in a hash order.
- `ListKeysAsync` lists keys in alphabetical order. Live lists them in a hash order.
- The storage limit uses the uncompressed JSON size, so it is stricter than live.

## Installation

### Wally

```toml
[server-dependencies]
Mock = "xonae/mock@0.1.0"
```
