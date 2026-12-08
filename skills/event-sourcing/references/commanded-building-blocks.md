# Commanded building blocks

Setup and the write side: application, event store, router, commands, aggregates, dispatch.
Examples use a `ledger` umbrella app.

## Contents

- Setup
- Commands
- Events
- Aggregates
- Router and middleware
- The public API
- Dispatch options
- Aggregate lifespan and snapshots
- Rules across aggregates (uniqueness)
- Common mistakes

## Setup

```elixir
# apps/ledger/mix.exs
defp deps do
  [
    {:commanded, "~> 1.4"},
    {:commanded_eventstore_adapter, "~> 1.4"},
    {:commanded_ecto_projections, "~> 1.4"},
    {:jason, "~> 1.4"},
    {:persistence, in_umbrella: true}
  ]
end
```

```elixir
defmodule Ledger.EventStore do
  use EventStore, otp_app: :ledger, schema: "ledger_events"
end

defmodule Ledger.App do
  use Commanded.Application,
    otp_app: :ledger,
    event_store: [
      adapter: Commanded.EventStore.Adapters.EventStore,
      event_store: Ledger.EventStore
    ]

  router Ledger.Router
end
```

```elixir
# config/config.exs
config :ledger, event_stores: [Ledger.EventStore]

config :ledger, Ledger.EventStore,
  serializer: Commanded.Serialization.JsonSerializer

config :ledger, Ledger.App, on_event_handler_error: :backoff

# config/runtime.exs
config :ledger, Ledger.EventStore,
  url: System.fetch_env!("LEDGER_EVENTSTORE_URL"),
  pool_size: 10
```

```sh
mix do event_store.create, event_store.init    # development and test
```

- The `schema:` option keeps the event store's tables in their own Postgres schema, so it can
  share a database with other contexts while staying isolated.
- Decide the column type before the first production deploy. The default is `bytea`. To query
  events with SQL choose `jsonb` (`EventStore.JsonbSerializer` plus the `jsonb` column and
  Postgrex types config from the EventStore guide). It cannot be changed afterwards without
  migrating the store.
- `Commanded.Serialization.JsonSerializer` supports the `JsonDecoder` protocol used below to
  restore types. The serializers shipped with EventStore do not.
- Give the event store a dedicated database role. The store installs triggers that reject
  `UPDATE` and `DELETE` on events. Do not give the application role rights to drop them.
- Start `Ledger.App` in the context's supervision tree, then the handlers and projectors after
  it.

```elixir
def start(_type, _args) do
  children = [
    Ledger.App,
    Ledger.Projectors.Supervisor,
    Ledger.Handlers.Supervisor
  ]

  Supervisor.start_link(children, strategy: :one_for_one, name: Ledger.Supervisor)
end
```

## Commands

A struct per command, named as an imperative in business language.

```elixir
defmodule Ledger.Accounts.Commands.DepositMoney do
  @enforce_keys [:account_id, :deposit_id, :amount_cents]
  defstruct [:account_id, :deposit_id, :amount_cents]
end
```

- Carry the aggregate's identity and everything the decision needs. The aggregate cannot look
  anything up.
- Carry a client-generated id for the thing being created (`deposit_id`) so a retried request
  is recognised as the same request.
- Validate shape and types before dispatch (in the public API with an embedded-schema
  changeset, or in a validation middleware). The aggregate should receive well-formed
  commands and only judge business rules.
- Never put a plain password, token or card number in a command. Hash or tokenise before
  building it. Commands may be logged by middleware.

## Events

```elixir
defmodule Ledger.Accounts.Events.MoneyDeposited do
  @derive Jason.Encoder
  @enforce_keys [:account_id, :deposit_id, :amount_cents, :balance_cents]
  defstruct [:account_id, :deposit_id, :amount_cents, :balance_cents, version: 1]
end
```

- Past tense, business language. One module per event.
- Include the aggregate's identity.
- After a JSON round trip only strings, numbers, booleans, lists and maps survive. Atoms
  become strings, `DateTime` becomes an ISO 8601 string, `Decimal` a string, and nested structs
  plain maps. Restore types with the decoder protocol:

```elixir
defimpl Commanded.Serialization.JsonDecoder, for: Ledger.Accounts.Events.AccountOpened do
  def decode(%{opened_at: opened_at} = event) do
    {:ok, opened_at, _offset} = DateTime.from_iso8601(opened_at)
    %{event | opened_at: opened_at}
  end
end
```

- Store money as integer minor units plus a currency code.
- Record what was decided, including values computed at decision time (the resulting balance,
  the applied rate). Do not make a replay recompute them with today's rules.
- Prefer several specific events over one generic `AccountUpdated` with a map of changes.

## Aggregates

```elixir
defmodule Ledger.Accounts.Account do
  @moduledoc "Decides everything about one account."

  defstruct [:account_id, status: :new, balance_cents: 0, deposit_ids: MapSet.new()]

  alias __MODULE__
  alias Ledger.Accounts.Commands.{DepositMoney, OpenAccount, WithdrawMoney}
  alias Ledger.Accounts.Events.{AccountOpened, MoneyDeposited, MoneyWithdrawn}

  @behaviour Commanded.Aggregates.Aggregate

  # Decisions

  @impl true
  def execute(%Account{status: :new}, %OpenAccount{} = cmd) do
    %AccountOpened{account_id: cmd.account_id, owner_id: cmd.owner_id, opened_at: cmd.opened_at}
  end

  def execute(%Account{}, %OpenAccount{}), do: {:error, :account_already_open}

  def execute(%Account{status: :new}, _command), do: {:error, :account_not_found}

  def execute(%Account{} = account, %DepositMoney{} = cmd) do
    cond do
      cmd.amount_cents <= 0 ->
        {:error, :invalid_amount}

      MapSet.member?(account.deposit_ids, cmd.deposit_id) ->
        # Same request again: accept and emit nothing.
        []

      true ->
        %MoneyDeposited{
          account_id: account.account_id,
          deposit_id: cmd.deposit_id,
          amount_cents: cmd.amount_cents,
          balance_cents: account.balance_cents + cmd.amount_cents
        }
    end
  end

  def execute(%Account{balance_cents: balance}, %WithdrawMoney{amount_cents: amount})
      when amount > balance,
      do: {:error, :insufficient_funds}

  def execute(%Account{} = account, %WithdrawMoney{} = cmd) do
    %MoneyWithdrawn{
      account_id: account.account_id,
      withdrawal_id: cmd.withdrawal_id,
      amount_cents: cmd.amount_cents,
      balance_cents: account.balance_cents - cmd.amount_cents
    }
  end

  # State

  @impl true
  def apply(%Account{} = account, %AccountOpened{account_id: id}),
    do: %Account{account | account_id: id, status: :open}

  def apply(%Account{} = account, %MoneyDeposited{} = event),
    do: %Account{
      account
      | balance_cents: event.balance_cents,
        deposit_ids: MapSet.put(account.deposit_ids, event.deposit_id)
    }

  def apply(%Account{} = account, %MoneyWithdrawn{} = event),
    do: %Account{account | balance_cents: event.balance_cents}
end
```

- `execute/2` returns an event, a list of events, `{:ok, events}`, `[]` or `nil` for "accepted,
  nothing to record", or `{:error, reason}`.
- No side effects and nothing non-deterministic in `execute/2`: timestamps and generated ids
  arrive in the command.
- `apply/2` must handle every event the aggregate has ever emitted, forever, and must not
  raise. It runs on every load.
- Make commands idempotent where a retry is plausible, as `DepositMoney` does.
- The aggregate is one process per instance and handles one command at a time. Concurrency
  conflicts on its stream are retried by Commanded.
- For several dependent events from one command, use `Commanded.Aggregate.Multi` so each step
  sees the state updated by the previous one.
- If the aggregate struct is snapshotted, everything in it must survive JSON. A `MapSet` does
  not: store a list, or add a `JsonDecoder` implementation for the aggregate that rebuilds it.

## Router and middleware

```elixir
defmodule Ledger.Router do
  use Commanded.Commands.Router

  alias Ledger.Accounts.Account
  alias Ledger.Accounts.Commands.{DepositMoney, OpenAccount, WithdrawMoney}

  middleware Ledger.Middleware.Validate
  middleware Commanded.Middleware.Logger

  identify Account, by: :account_id, prefix: "account-"

  dispatch [OpenAccount, DepositMoney, WithdrawMoney], to: Account
end
```

- `identify ... prefix:` sets the stream name (`account-<id>`). Never change a prefix once
  events exist: the aggregate would look in a different stream and find nothing.
- Dispatching straight to the aggregate (`to: Account`) uses `execute/2`. A separate command
  handler module is only needed when a command must be adapted before it reaches the
  aggregate.
- Middleware runs for every command in order. Use it for validation, authorisation,
  auditing and correlation ids.
- `Commanded.Middleware.Logger` logs the command name and duration. Before enabling any
  middleware that records command payloads (such as `commanded_audit_middleware`), make sure
  commands carry no secrets or personal data, or filter those fields.

```elixir
defmodule Ledger.Middleware.Validate do
  @behaviour Commanded.Middleware

  alias Commanded.Middleware.Pipeline

  @impl true
  def before_dispatch(%Pipeline{command: command} = pipeline) do
    case Ledger.Validation.validate(command) do
      :ok -> pipeline
      {:error, errors} -> pipeline |> Pipeline.respond({:error, {:validation, errors}}) |> Pipeline.halt()
    end
  end

  @impl true
  def after_dispatch(pipeline), do: pipeline

  @impl true
  def after_failure(pipeline), do: pipeline
end
```

## The public API

Other contexts and the web layer see functions, not commands.

```elixir
defmodule Ledger do
  alias Ledger.Accounts.Commands.DepositMoney
  alias Ledger.Projections

  def deposit(scope, account_id, deposit_id, amount_cents) do
    with :ok <- Ledger.Policy.authorize(scope, :deposit, account_id) do
      Ledger.App.dispatch(
        %DepositMoney{account_id: account_id, deposit_id: deposit_id, amount_cents: amount_cents},
        consistency: [Ledger.Projectors.Balance],
        metadata: %{"actor_id" => scope.user.id},
        correlation_id: scope.request_id
      )
    end
  end

  def get_balance(scope, account_id), do: Projections.Balances.get(scope, account_id)
end
```

- Authorise here, before dispatch, against data that is current. Do not authorise inside a
  projector or from a read model that may be stale.
- Metadata is stored with every event forever. Put an opaque actor id in it, never an email
  address or name.
- Metadata keys must be strings. Values survive only as strings, numbers and booleans.

## Dispatch options

| Option | Effect |
| --- | --- |
| `consistency: :eventual` | Default. Returns when the events are stored |
| `consistency: :strong` | Also waits for every handler declared `consistency: :strong` |
| `consistency: [Handler]` | Waits only for the named strongly consistent handlers |
| `include_execution_result: true` | Returns `{:ok, %ExecutionResult{events: ..., aggregate_version: ...}}` |
| `include_aggregate_version: true` | Returns `{:ok, version}`. Store `metadata.stream_version` in the read model to wait for it or use it as an ETag |
| `causation_id:`, `correlation_id:` | Tracing ids stored with the events |
| `metadata: %{}` | Extra string-keyed data stored with the events |
| `timeout:` | Milliseconds to wait for the aggregate, default 5000. The calling process exits if it is exceeded |

A strongly consistent dispatch that waits longer than `dispatch_consistency_timeout` (five
seconds by default) returns `{:error, :consistency_timeout}`. The
events were stored. Treat it as "accepted, read model not caught up yet", not as a failure to
retry.

## Aggregate lifespan and snapshots

Aggregate processes stay in memory until told otherwise. Stop idle ones:

```elixir
defmodule Ledger.Accounts.Lifespan do
  @behaviour Commanded.Aggregates.AggregateLifespan

  def after_event(%Ledger.Accounts.Events.AccountClosed{}), do: :stop
  def after_event(_event), do: :timer.minutes(10)
  def after_command(_command), do: :timer.minutes(10)
  def after_error(_error), do: :timer.minutes(1)
end

# in the router
dispatch [OpenAccount, DepositMoney, WithdrawMoney], to: Account, lifespan: Ledger.Accounts.Lifespan
```

Snapshots shorten the replay for long streams. Add them when loading is measurably slow, not
before:

```elixir
config :ledger, Ledger.App,
  snapshotting: %{
    Ledger.Accounts.Account => [snapshot_every: 200, snapshot_version: 1]
  }
```

- Increment `snapshot_version` every time the aggregate struct or its `apply/2` logic changes.
  Old snapshots are then ignored and state is rebuilt from events.
- The snapshot is JSON. Derive `Jason.Encoder` on the aggregate and restore non-JSON types.
- A very long stream is often a modelling signal. Consider closing the books: end the stream
  with a summary event and start a new one per period.

## Rules across aggregates

An aggregate sees only its own stream. A rule such as "email must be unique" spans all of
them. Options, from simplest:

1. **A unique constraint in a strongly consistent projection.** Check the read model before
   dispatch, and let the projector's unique index be the real guard. A rare race produces a
   duplicate that a process manager compensates (for example by rejecting the second
   registration). Good enough for most cases.
2. **A reservation aggregate.** An aggregate whose identity is the unique value
   (`email-<hash>`). Dispatch `ReserveEmail` first: the second attempt is rejected by the
   aggregate because it already exists. Strong, at the cost of an extra step.
3. **A plain Ecto table with a unique index**, written before dispatch. Simple and strong, but
   it is state outside the event store that must be kept in step.

Pick by the cost of a duplicate. Do not query a projection inside `execute/2`.

## Common mistakes

- Calling `Repo`, another context or the clock from `execute/2`.
- An `apply/2` clause missing for an old event, so loading an old aggregate crashes.
- Copying every event field into aggregate state "in case it is needed".
- One huge aggregate (`Customer` with orders, invoices, tickets) that serialises unrelated
  work. Split by invariant.
- Commands named after CRUD (`UpdateAccount`) producing events named after CRUD
  (`AccountUpdated`). The log then says nothing about what happened.
- Dispatching commands from the web layer or another context instead of through the public
  API.
- Changing the stream prefix or the event module names after go-live.

## References

- Aggregates: https://hexdocs.pm/commanded/aggregates.html
- Commands, routing, middleware: https://hexdocs.pm/commanded/commands.html
- Events: https://hexdocs.pm/commanded/events.html
- Serialization: https://hexdocs.pm/commanded/serialization.html
- EventStore getting started: https://hexdocs.pm/eventstore/getting-started.html
