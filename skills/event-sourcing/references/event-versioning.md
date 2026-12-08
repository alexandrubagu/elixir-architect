# Changing events safely

Events are stored forever and replayed by code that did not exist when they were written.
Every change to an event is a change to a permanent data format. This is the hardest
long-term problem in event sourcing, so plan for it from the first event.

## Contents

- What is stored
- The compatibility rule
- Which change needs what
- Additive changes
- Upcasting
- Renaming or moving an event module
- Changing meaning
- Splitting, merging and retiring events
- Snapshots and process manager state
- Integration events
- Testing
- When rewriting the store is justified

## What is stored

For each event the store keeps:

- `event_type`: by default the module name as a string, for example
  `"Elixir.Ledger.Accounts.Events.MoneyDeposited"`.
- `data`: the struct serialised to JSON.
- `metadata`, ids, stream and timestamps.

On read, the type string is turned back into a struct module, the JSON is decoded into that
struct (unknown keys are dropped, missing keys take the struct's defaults, nested maps come
back with atom keys), the `JsonDecoder` protocol runs if implemented, and then the `Upcaster`
protocol runs if implemented.

Two consequences:

1. The module name is part of the stored data.
2. The struct's defaults are your first, free line of compatibility.

## The compatibility rule

New code must read every event ever written. Old events are never edited. All change is made
on the read path.

## Which change needs what

| Change | Safe as is? | What to do |
| --- | --- | --- |
| Add an optional field | Yes | Give it a default in `defstruct`. Handle the default everywhere |
| Add a required field | No | Add it with a default, upcast old events to a sensible value, then treat it as required |
| Remove a field | Yes, on read | Delete it from the struct. Old JSON keeps it, unread |
| Rename a field | No | Upcast: copy the old key into the new one |
| Change a field's type or unit | No | Upcast, or add a new field and keep the old one |
| Rename or move the module | No | Keep the stored type name resolvable (see below) |
| Change what the event means | No | It is a new event. Add a new module |
| Split one event into two, or merge two | No | New events going forward, and upcast or handle both |
| Delete an event type | No | Keep the module while any stored event has that type |

## Additive changes

The cheapest change, and the one to aim for.

```elixir
defmodule Ledger.Accounts.Events.MoneyDeposited do
  @derive Jason.Encoder
  defstruct [:account_id, :deposit_id, :amount_cents, :balance_cents, channel: "unknown"]
end
```

Events stored before `channel` existed load with `"unknown"`. Every consumer (aggregate
`apply/2`, projectors, process managers) must accept the default.

Do not give a new field a default that lies. If old deposits were all made at a branch, the
default can be `"branch"`. If you do not know, say `"unknown"` and let consumers handle it.

## Upcasting

An upcaster transforms a stored event into the current shape each time it is read. Handlers,
aggregates and process managers then only ever see the latest version.

```elixir
defimpl Commanded.Event.Upcaster, for: Ledger.Accounts.Events.MoneyDeposited do
  alias Ledger.Accounts.Events.MoneyDeposited

  # v1 stored `amount` in whole currency units, v2 stores `amount_cents`.
  def upcast(%MoneyDeposited{version: 1} = event, _metadata) do
    %MoneyDeposited{event | amount_cents: event.amount * 100, amount: nil, version: 2}
  end

  def upcast(%MoneyDeposited{} = event, _metadata), do: event
end
```

- Put an explicit `version` field in every event from day one (`defstruct [..., version: 1]`)
  and let upcasters match on it. Without it you have to infer the version from which keys
  are present.
- The struct default stays `1` forever, because it is what an event stored without the key
  loads as. Code that emits a newer shape sets `version: 2` explicitly.
- The struct must still declare the old key (`:amount`) for the JSON decoder to keep it long
  enough to upcast. Keep retired keys in the struct, documented as legacy.
- Chain versions one step at a time (1 to 2, 2 to 3). Never rewrite an old upcaster.
- An upcaster must be pure and total: no lookups, no clock, and a clause for every version
  ever written. It runs on every read of every such event.
- An upcaster may return a different struct, which is how an event is replaced:

```elixir
defimpl Commanded.Event.Upcaster, for: Ledger.Accounts.Events.AccountUpdated do
  def upcast(%{changes: %{status: "frozen"}} = old, _metadata),
    do: %Ledger.Accounts.Events.AccountFrozen{account_id: old.account_id}

  def upcast(old, _metadata), do: old
end
```

- If a value cannot be derived from the old event alone, the upcaster cannot invent it. Use an
  explicit "unknown" value and handle it downstream.

## Renaming or moving an event module

With the default type provider the stored type is the module name. Renaming
`Ledger.Events.MoneyDeposited` to `Ledger.Accounts.Events.MoneyDeposited` makes every stored
event of that type unreadable.

Options, in order of preference:

1. **Do not rename.** Event module names are data. Refactor everything around them.
2. **Use stable type names from the start** with a custom type provider that maps strings to
   modules, so modules can move freely:

```elixir
defmodule Ledger.EventTypes do
  @behaviour Commanded.EventStore.TypeProvider

  @types %{
    "ledger.account_opened" => Ledger.Accounts.Events.AccountOpened,
    "ledger.money_deposited" => Ledger.Accounts.Events.MoneyDeposited
  }
  @names Map.new(@types, fn {name, module} -> {module, name} end)

  @impl true
  def to_string(%module{}), do: Map.fetch!(@names, module)

  @impl true
  def to_struct(name), do: struct(Map.fetch!(@types, name))
end

# config/config.exs
config :commanded, type_provider: Ledger.EventTypes
```

   The type provider setting is global to Commanded, so one provider must cover every
   event-sourced context in the umbrella, plus snapshot and process manager state types.
   Adopt it before the first production event. Introducing it later needs the map to also
   accept the old `"Elixir...."` names in `to_struct/1`.
3. **Leave the old module in place as a shell** and upcast it to the new struct. The old name
   keeps resolving, new events are written under the new name.

## Changing meaning

If the business meaning changes, the old event is still true about the past. Add a new event
and stop emitting the old one. Keep handling the old one everywhere.

A sign you are about to change meaning: you want to "fix" old events because the rule
changed. The old events record decisions made under the old rule. Leave them.

## Splitting, merging and retiring events

- **Split** (`OrderPlaced` becomes `OrderPlaced` and `PaymentAuthorised`): emit both going
  forward. Old `OrderPlaced` events still imply the payment, so consumers either handle the old
  shape too, or the upcaster marks old events (`version: 1`) and the projector treats version 1
  as including the payment.
- **Merge**: emit the new event going forward and keep handling the old ones.
- **Retire**: stop emitting. The module and its `apply/2` and projector clauses stay as long
  as any stored event has that type. Mark it `@moduledoc "Legacy. No longer emitted since ..."`.

## Snapshots and process manager state

- Aggregate snapshots are derived data. Whenever the aggregate struct or `apply/2` changes,
  increment `snapshot_version` in config and old snapshots are ignored.
- Process manager state is also stored as a snapshot, and it is not derived: it is the only
  record of where a running process is. Changing the struct affects in-flight instances. Add
  fields with defaults, never remove or rename a field that a running instance needs, and
  drain long-running processes before an incompatible change.

## Integration events

The events published to other contexts are a separate, smaller contract with their own
`version` number. Upcasting does not apply to them: consumers are other code.

- Additive changes keep the version.
- A breaking change is published as a new version alongside the old one until every consumer
  has moved, then the old one is removed.
- Changing a domain event must not change the integration payload by accident. The translation
  function between them is where that is controlled, and it has a contract test.

## Testing

Keep a fixture of real stored JSON for every version of every event and assert that current
code reads it:

```elixir
test "v1 MoneyDeposited upcasts to cents" do
  stored = ~s({"account_id":"a1","deposit_id":"d1","amount":25,"balance_cents":2500,"version":1})

  event =
    stored
    |> Commanded.Serialization.JsonSerializer.deserialize(type: "Elixir.Ledger.Accounts.Events.MoneyDeposited")
    |> Commanded.Event.Upcaster.upcast(%{})

  assert %MoneyDeposited{amount_cents: 2500, version: 2} = event
end
```

- Add a fixture in the same pull request that changes an event. Never edit an old fixture.
- Before deploying an event change, replay a copy of production events through the new code in
  staging: load every aggregate type and rebuild the projections.
- A deploy runs old and new code side by side for a while. New events must be readable by the
  previous release, so ship "read the new shape" before "write the new shape" when the change
  is not purely additive.

## When rewriting the store is justified

Almost never. Copy-and-transform migrations of the event store (read every event, write a
transformed copy to a new store, switch over) are for the cases upcasting cannot solve:
removing personal data that should not have been stored, or an upcaster chain so long that
replay cost is a real problem. Treat it as a data migration project with a rollback plan, not
as a refactoring.

## References

- Upcasting events: https://hexdocs.pm/commanded/events.html#upcasting-events
- Serialization and decoding: https://hexdocs.pm/commanded/serialization.html
- Aggregate snapshots: https://hexdocs.pm/commanded/aggregates.html#aggregate-state-snapshots
- Greg Young, Versioning in an Event Sourced System: https://leanpub.com/esversioning
