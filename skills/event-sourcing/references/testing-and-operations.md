# Testing and operating an event-sourced context

## Contents

- Test strategy
- Aggregate tests
- Test environment
- Integration tests through the public API
- Projector, handler and process manager tests
- Contract and compatibility tests
- Deployment
- Database tasks in a release
- Monitoring
- Runbooks

## Test strategy

| Layer | What it proves | Speed | Share of tests |
| --- | --- | --- | --- |
| Aggregate, as pure functions | Business rules: given events, when command, then events or error | Microseconds, `async: true` | Most |
| Upcasters and serialisation | Stored JSON of every version still loads | Fast | One per event version |
| Projector | An event sequence produces the expected rows | Needs the database | A few per projector |
| Process manager | The right command follows each event, including failures | Fast for pure parts | Each path |
| Public API, end to end | Dispatch, routing, middleware, projection, query work together | Slowest | A few per use case |

## Aggregate tests

Aggregates are plain modules, so test them without Commanded running:

```elixir
defmodule Ledger.Accounts.AccountTest do
  use ExUnit.Case, async: true

  alias Ledger.Accounts.Account
  alias Ledger.Accounts.Commands.WithdrawMoney
  alias Ledger.Accounts.Events.{AccountOpened, MoneyDeposited, MoneyWithdrawn}

  defp given(events), do: Enum.reduce(events, %Account{}, &Account.apply(&2, &1))

  test "withdrawing within the balance records the new balance" do
    account =
      given([
        %AccountOpened{account_id: "a1", owner_id: "o1"},
        %MoneyDeposited{account_id: "a1", deposit_id: "d1", amount_cents: 500, balance_cents: 500}
      ])

    assert %MoneyWithdrawn{amount_cents: 200, balance_cents: 300} =
             Account.execute(account, %WithdrawMoney{account_id: "a1", withdrawal_id: "w1", amount_cents: 200})
  end

  test "withdrawing more than the balance is refused" do
    account = given([%AccountOpened{account_id: "a1", owner_id: "o1"}])

    assert {:error, :insufficient_funds} =
             Account.execute(account, %WithdrawMoney{account_id: "a1", withdrawal_id: "w1", amount_cents: 1})
  end
end
```

- One test for the accepted case and one for every reason a command can be refused.
- Build state from events, never by setting struct fields directly. That also tests `apply/2`.
- Test idempotency: the same command twice yields no second event.
- Property tests fit well: for any sequence of valid commands, an invariant holds (the balance
  never goes negative).

## Test environment

Use the in-memory event store for speed. Keep the JSON serializer so that serialisation
mistakes are caught:

```elixir
# config/test.exs
config :ledger, Ledger.App,
  event_store: [
    adapter: Commanded.EventStore.Adapters.InMemory,
    serializer: Commanded.Serialization.JsonSerializer
  ]

config :ledger, consistency: :strong
```

```elixir
# test/support/commanded_case.ex
defmodule Ledger.CommandedCase do
  use ExUnit.CaseTemplate

  using do
    quote do
      import Commanded.Assertions.EventAssertions
    end
  end

  setup do
    {:ok, _apps} = Application.ensure_all_started(:ledger)

    on_exit(fn ->
      :ok = Application.stop(:ledger)
      Ledger.TestStorage.truncate_read_models!()
    end)

    :ok
  end
end
```

- Restarting the application between tests resets the in-memory store and every aggregate
  and handler process. These tests cannot be `async`.
- When truncating read model tables, include `projection_versions`. Otherwise projectors
  think they have already seen the events of the next test.
- Read the consistency setting when defining handlers
  (`consistency: Application.compile_env(:ledger, :consistency, :eventual)`) so tests run
  strongly consistent and never sleep.
- Run a smaller suite against the real Postgres EventStore in CI as well. The in-memory
  adapter does not exercise subscriptions, advisory locks or stream deletion.

## Integration tests through the public API

```elixir
defmodule Ledger.DepositTest do
  use Ledger.CommandedCase

  alias Ledger.Accounts.Events.MoneyDeposited

  test "a deposit is visible in the balance" do
    account_id = Ecto.UUID.generate()
    :ok = Ledger.open_account(scope(), account_id)

    :ok = Ledger.deposit(scope(), account_id, Ecto.UUID.generate(), 2_500)

    assert_receive_event(Ledger.App, MoneyDeposited, fn event ->
      assert event.balance_cents == 2_500
    end)

    assert {:ok, %{balance_cents: 2_500}} = Ledger.get_balance(scope(), account_id)
  end
end
```

- Assert on published events with `assert_receive_event/3,4` and on correlation with
  `assert_correlated/4`.
- Use `wait_for_event/2,3` when a later step depends on an eventually consistent handler.
  Never `Process.sleep/1`.
- To set up history without replaying commands, append events directly with
  `Commanded.EventStore.append_to_stream/4`, then dispatch.
- Test authorisation here: a scope without permission is refused before anything is stored.

## Projector, handler and process manager tests

- **Projectors**: dispatch commands (or append events) and query the read model through the
  public API. Include a rebuild test: truncate the projection, reset the projector, and assert
  the same rows come back.
- **Side-effect handlers**: assert the Oban job was enqueued (`assert_enqueued`), then test the
  worker separately, twice with the same args.
- **Process managers**: `interested?/1`, `handle/2`, `apply/2` and `error/3` are plain
  functions. Call them directly for every path, including each failure and compensation.
  Add one end-to-end test for the happy path and one for a failure.

## Contract and compatibility tests

- A fixture of stored JSON for each event version, deserialised and upcast by current code
  (see [event-versioning.md](event-versioning.md)).
- A shape test for each integration event payload.
- An erasure test when personal data is involved (see [pii-and-erasure.md](pii-and-erasure.md)).

## Deployment

**Single node** needs no extra configuration.

**Several nodes** have three supported shapes. Choose one deliberately:

| Shape | Configuration | Notes |
| --- | --- | --- |
| Distributed Erlang cluster | `registry: :global`, `pubsub` set to Phoenix.PubSub | One aggregate process per identity across the cluster |
| Several unconnected nodes | `registry: :local`, `pubsub` over Phoenix.PubSub with a shared adapter | Follow the Commanded deployment guide exactly |
| One node runs the context | A release that starts the event-sourced app on one node only | Simplest. Scale the web and other contexts separately |

Facts that hold in every shape:

- A named subscription runs on one node at a time, enforced by a Postgres advisory lock. A
  handler does not run in parallel with itself.
- Concurrent writes to one stream are detected by the store's expected-version check and the
  command is retried, so two nodes cannot both append conflicting events.
- During a rolling deploy old and new code run together. New events must be readable by the
  old release (see versioning), and a handler may move between nodes.
- EventStore relies on `LISTEN/NOTIFY` and advisory locks, which need a session-level
  connection. Behind PgBouncer in transaction mode, configure the session-mode URL as the
  EventStore guide describes.
- Size the event store's connection pool separately from the Ecto repo's.

Start order in the context's supervisor: the Commanded application, then projectors, then
process managers and other handlers. Stop the endpoint first on shutdown so in-flight commands
finish.

## Database tasks in a release

Mix is not available in a release. Ship a module and call it with `eval`:

```elixir
defmodule Ledger.Release do
  @app :ledger

  def init_event_store do
    config = load_config()
    :ok = EventStore.Tasks.Create.exec(config, [])
    :ok = EventStore.Tasks.Init.exec(config, [])
  end

  def migrate_event_store do
    :ok = EventStore.Tasks.Migrate.exec(load_config(), [])
  end

  defp load_config do
    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:ok, _} = Application.ensure_all_started(:ssl)
    :ok = Application.load(@app)
    Ledger.EventStore.config()
  end
end
```

```sh
bin/shop eval "Ledger.Release.migrate_event_store()"
```

Run the event store migration when upgrading the `eventstore` library, as its upgrade notes
say. Read models are migrated with ordinary Ecto migrations.

## Monitoring

Watch these, and alert on the first three:

- **Handler lag**: latest event number in the store minus each subscription's last
  acknowledged event number. A projector that falls behind serves stale data. A stuck one
  never catches up.
- **Handler errors and restarts**: a handler in backoff or a restarting supervisor.
- **Dispatch errors**: `:consistency_timeout` and aggregate execution timeouts.
- Command duration and rate by command type.
- Aggregate process count and memory, to tune lifespans.
- Event store size and growth, and stream length for the longest streams.
- Replay duration for each projection, measured in staging.

Commanded and EventStore emit `:telemetry` events. EventStore's are under
`[:eventstore, <operation>, :start | :stop | :exception]`, for example
`[:eventstore, :append_to_stream, :stop]`. Attach them to your metrics reporter, and use
`opentelemetry_commanded` if you trace with OpenTelemetry. Check the module docs of the
installed version for the exact Commanded event names.

Log correlation and causation ids with every command, and carry the correlation id from the
HTTP request through dispatch, handlers and Oban jobs.

## Runbooks

**A read model is wrong or behind.**
Check the projector's process and its last error. If it is stuck on an event, fix the cause
and deploy: it resumes from where it stopped. If the data is wrong, rebuild (see
[projections-and-process-managers.md](projections-and-process-managers.md)).

**A handler crashes in a loop.**
With `on_event_handler_error: :backoff` the application stays up. Find the failing event from
the log (event number and type), reproduce it in a test with that event's stored JSON, fix,
deploy. Skip the event only for a side-effect handler, and record that you did.

**An aggregate cannot be loaded.**
Usually an `apply/2` clause is missing for an old event, an event module was renamed, or a
snapshot does not match the current struct. Restore the clause or the module name, or bump
`snapshot_version`. Never edit events to make code work.

**A command was accepted that should not have been.**
The events are facts now. Correct forward with a compensating command and event
(`DepositReversed`), fix the rule, and add the missing test.

**A wrong event was stored because of a bug.**
Same: compensate forward. If projections are affected, fix the projector to account for the
correction and rebuild.

**An erasure request.**
Follow the runbook in [pii-and-erasure.md](pii-and-erasure.md).

**Replays take too long.**
Add batching to the projector, build the new projection beside the old one, snapshot long
aggregates, and consider closing long streams per period.

## References

- Testing: https://hexdocs.pm/commanded/testing.html
- Deployment: https://hexdocs.pm/commanded/deployment.html
- EventStore cluster guide: https://hexdocs.pm/eventstore/cluster.html
- EventStore upgrades: https://hexdocs.pm/eventstore/upgrades.html
- `opentelemetry_commanded`: https://hex.pm/packages/opentelemetry_commanded
