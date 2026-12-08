# Projections, event handlers and process managers

The read side and everything else that reacts to events.

## Contents

- How subscriptions behave
- Event handlers
- Ecto projectors
- Consistency for callers
- Rebuilding a projection
- Error handling
- Side effects and replay safety
- Publishing integration events
- Process managers
- Process manager or Oban?
- Common mistakes

## How subscriptions behave

Every handler, projector and process manager is a supervised process with a named, persistent
subscription to the event store.

- **The name is the identity.** The store remembers the last event acknowledged under that
  name. Change the name and the handler starts again from `start_from`.
- **At-least-once delivery.** An event is redelivered if the handler crashed before
  acknowledging it.
- **One instance per name.** Across all nodes only one process holds the subscription (a
  Postgres advisory lock), so events arrive in order, one at a time.
- **Global order.** A handler subscribed to all streams sees events in the order they were
  stored, across aggregates.
- **A stuck handler blocks itself only.** It stops making progress on the event it cannot
  process. Other handlers continue.

`start_from` matters only the first time a name subscribes:

| Value | Use for |
| --- | --- |
| `:origin` (default) | Projectors. They need the whole history |
| `:current` | Side-effect handlers added to a system with history: email, webhooks, integration publishing |

## Event handlers

```elixir
defmodule Ledger.Handlers.LowBalanceAlert do
  use Commanded.Event.Handler,
    application: Ledger.App,
    name: "Ledger.Handlers.LowBalanceAlert",
    start_from: :current

  alias Ledger.Accounts.Events.MoneyWithdrawn

  @impl Commanded.Event.Handler
  def handle(%MoneyWithdrawn{balance_cents: balance} = event, %{event_id: event_id})
      when balance < 10_000 do
    %{account_id: event.account_id, event_id: event_id}
    |> Ledger.Workers.SendLowBalanceAlert.new()
    |> Ledger.Oban.insert()
    |> case do
      {:ok, _job} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
```

- `handle/2` returns `:ok` or `{:error, reason}`. Events without a matching clause are skipped
  by a generated catch-all.
- Write the name as a string literal. `name: __MODULE__` works until someone renames or moves
  the module, and then the handler replays everything.
- Metadata has atom keys for system values (`:event_id`, `:event_number`, `:stream_id`,
  `:stream_version`, `:correlation_id`, `:causation_id`, `:created_at`) and string keys for
  what you passed at dispatch.
- When a handler dispatches a command, pass `causation_id: metadata.event_id` and
  `correlation_id: metadata.correlation_id`.
- For high-volume projections a handler can take batches (`batch_size:` and `handle_batch/1`).
  A failed batch is redelivered whole, so the handler must tolerate seeing events again.

## Ecto projectors

```elixir
# The read model: an ordinary Ecto schema, shaped for one query
defmodule Ledger.Projections.Balance do
  use Ecto.Schema

  @primary_key {:account_id, :binary_id, autogenerate: false}
  @schema_prefix "ledger"
  schema "balances" do
    field :owner_id, :binary_id
    field :balance_cents, :integer, default: 0
    field :stream_version, :integer
    timestamps()
  end
end

defmodule Ledger.Projectors.Balance do
  use Commanded.Projections.Ecto,
    application: Ledger.App,
    repo: Persistence.Repo,
    name: "Ledger.Projectors.Balance",
    consistency: :strong

  import Ecto.Query

  alias Ledger.Accounts.Events.{AccountOpened, MoneyDeposited, MoneyWithdrawn}
  alias Ledger.Projections.Balance

  project %AccountOpened{} = event, metadata, fn multi ->
    Ecto.Multi.insert(multi, :balance, %Balance{
      account_id: event.account_id,
      owner_id: event.owner_id,
      stream_version: metadata.stream_version
    })
  end

  project %MoneyDeposited{} = event, metadata, fn multi ->
    set_balance(multi, event.account_id, event.balance_cents, metadata.stream_version)
  end

  project %MoneyWithdrawn{} = event, metadata, fn multi ->
    set_balance(multi, event.account_id, event.balance_cents, metadata.stream_version)
  end

  defp set_balance(multi, account_id, balance_cents, version) do
    query = from b in Balance, where: b.account_id == ^account_id

    Ecto.Multi.update_all(multi, :balance, query,
      set: [balance_cents: balance_cents, stream_version: version, updated_at: DateTime.utc_now()]
    )
  end
end
```

- The library records the last projected event number per projector in a `projection_versions`
  table, in the same transaction as your changes. That makes each projection exactly-once in
  effect, as long as everything you do is inside the `Ecto.Multi`.
- The `projection_versions` table needs a migration (see the library's getting started guide).
  With one database, all projectors share it.
- One projector per read model, one read model per query or screen. Many small projectors are
  normal. A projector that feeds five screens cannot be rebuilt for one of them.
- A projector contains no business rules and never rejects an event. It writes what the event
  says.
- Do not read other read models or call other contexts inside a projector. If a projection
  needs data from another aggregate, the event should carry it, or this projector should also
  project that aggregate's events.
- Do no side effects in a projector. Use `after_update/3` only for things that are safe to
  repeat on a rebuild, such as a PubSub broadcast to refresh a LiveView.
- Read models are private to the context. Other contexts query them through the public API.

## Consistency for callers

- Declare `consistency: :strong` on the few projectors that back "write then show" pages, and
  let callers name them: `dispatch(command, consistency: [Ledger.Projectors.Balance])`.
- Everything else stays `:eventual`. The UI shows the command was accepted and updates when
  the read model changes (LiveView plus a PubSub broadcast from `after_update/3`).
- Alternatively dispatch with `include_aggregate_version: true`, store
  `metadata.stream_version` in the read model as above, and query for a row at or above that
  version.
- Never raise global consistency to `:strong` to fix a flaky page. One slow handler then
  delays every command.

## Rebuilding a projection

Reasons: a bug in the projector, a new column, a new read model over old events.

**Preferred in production: build beside, then switch.**

1. Add a new table and a new projector with a new name (`"Ledger.Projectors.Balance.V2"`),
   `start_from: :origin`.
2. Deploy. The new projector replays the history while the old one keeps serving.
3. When it has caught up (its row in `projection_versions` is near the latest event number),
   switch the queries to the new table.
4. Remove the old projector, its table, its `projection_versions` row and its subscription.

No downtime, and the old read model stays available if the new one is wrong.

**In place, with a gap in service:**

1. Stop the projector.
2. In one transaction: delete its row from `projection_versions` and truncate its tables.
3. Reset its subscription: `mix commanded.reset --app Ledger.App --handler "Ledger.Projectors.Balance"`,
   or in a release `Ledger.EventStore.delete_all_streams_subscription("Ledger.Projectors.Balance")`
   before starting it again.
4. Start it. It replays from the origin.

Know how long a full replay takes before you need one. Measure it in staging with production
volume. If it is hours, use batching and the build-beside approach.

## Error handling

The default is to stop the handler on error. Its supervisor restarts it, it hits the same
event, and repeated crashes can exhaust the supervisor and bring the application down.

Set a safer default for the whole Commanded application:

```elixir
config :ledger, Ledger.App, on_event_handler_error: :backoff
```

`:backoff` retries the failing event with an increasing delay, up to 24 hours. The handler is
still stuck until someone fixes the cause, but the application stays up. Alert on it.

For finer control implement `error/3` in a handler:

```elixir
@impl Commanded.Event.Handler
def error({:error, :mailer_unavailable}, _event, %{context: context}) do
  attempts = Map.get(context, :attempts, 0)

  if attempts < 5,
    do: {:retry, :timer.seconds(2 ** attempts), Map.put(context, :attempts, attempts + 1)},
    else: {:stop, :mailer_unavailable}
end

def error({:error, reason}, _event, _failure_context), do: {:stop, reason}
```

- Transient failures: retry with a delay.
- Permanent failures (a bug, an event the code cannot handle): stop, alert, fix and deploy.
  The event is redelivered afterwards.
- `:skip` drops the event for that handler for good. Never skip in a projector: the read
  model is then silently wrong. Skip only in a side-effect handler, and log it.

## Side effects and replay safety

A handler that emails, charges or calls an API has two hazards: redelivery and replay.

- Keep the handler itself free of side effects. It enqueues an Oban job in one insert and
  returns. The job does the work, with retries, and uses the event's `event_id` as its
  idempotency key.
- Use `start_from: :current` so that adding the handler to a system with history does not
  process the past.
- Never reset a side-effect handler to the origin. If a projector and a side effect share a
  module, a rebuild re-sends everything: keep them in separate handlers.
- Prefer deriving "should this be sent?" from state ("welcome email not sent yet") over
  "this event was seen".

## Publishing integration events

The handler shown in the skill's "Integration with other contexts" section calls this:

```elixir
defmodule Ledger.IntegrationEvents do
  @moduledoc "Integration events published by Ledger. A public, versioned contract."

  alias Ledger.Accounts.Events.AccountOpened

  def publish_account_opened(%AccountOpened{} = event, event_id, correlation_id) do
    payload = %{
      "event_id" => event_id,
      "type" => "ledger.account_opened",
      "version" => 1,
      "occurred_at" => DateTime.to_iso8601(event.opened_at),
      "correlation_id" => correlation_id,
      "data" => %{"account_id" => event.account_id, "owner_id" => event.owner_id}
    }

    jobs =
      for {worker, opts} <- subscribers(payload["type"]) do
        Oban.Job.new(payload, Keyword.put(opts, :worker, worker))
      end

    _inserted = Ledger.Oban.insert_all(jobs)
    :ok
  end

  defp subscribers(type) do
    :ledger |> Application.get_env(:subscribers, %{}) |> Map.get(type, [])
  end
end
```

A database failure raises, the handler fails, and the event is delivered again. A crash after
the insert and before the acknowledgement publishes twice with the same `event_id`, which
consumers deduplicate (`elixir-architect:oban-messaging`).

## Process managers

A process manager coordinates a business process across aggregates: it listens for events and
dispatches the next command. It holds only the state it needs to do that.

```elixir
defmodule Ledger.ProcessManagers.Transfer do
  use Commanded.ProcessManagers.ProcessManager,
    application: Ledger.App,
    name: "Ledger.ProcessManagers.Transfer"

  @derive Jason.Encoder
  defstruct [:transfer_id, :from, :to, :amount_cents, :status]

  alias __MODULE__
  alias Ledger.Accounts.Commands.{DepositMoney, RefundWithdrawal, WithdrawMoney}
  alias Ledger.Transfers.Commands.{CompleteTransfer, FailTransfer}
  alias Ledger.Transfers.Events.{TransferCompleted, TransferFailed, TransferRequested}
  alias Ledger.Accounts.Events.{MoneyDeposited, MoneyWithdrawn}

  # Routing: which instance does this event belong to?
  def interested?(%TransferRequested{transfer_id: id}), do: {:start, id}
  def interested?(%MoneyWithdrawn{transfer_id: id}) when not is_nil(id), do: {:continue, id}
  def interested?(%MoneyDeposited{transfer_id: id}) when not is_nil(id), do: {:continue, id}
  def interested?(%TransferCompleted{transfer_id: id}), do: {:stop, id}
  def interested?(%TransferFailed{transfer_id: id}), do: {:stop, id}
  def interested?(_event), do: false

  # Reactions: which command comes next?
  def handle(%Transfer{}, %TransferRequested{} = e) do
    %WithdrawMoney{
      account_id: e.from,
      withdrawal_id: e.transfer_id,
      transfer_id: e.transfer_id,
      amount_cents: e.amount_cents
    }
  end

  def handle(%Transfer{} = pm, %MoneyWithdrawn{}) do
    %DepositMoney{
      account_id: pm.to,
      deposit_id: pm.transfer_id,
      transfer_id: pm.transfer_id,
      amount_cents: pm.amount_cents
    }
  end

  def handle(%Transfer{} = pm, %MoneyDeposited{}), do: %CompleteTransfer{transfer_id: pm.transfer_id}

  # State
  def apply(%Transfer{} = pm, %TransferRequested{} = e) do
    %Transfer{pm | transfer_id: e.transfer_id, from: e.from, to: e.to, amount_cents: e.amount_cents, status: :withdrawing}
  end

  def apply(%Transfer{} = pm, %MoneyWithdrawn{}), do: %Transfer{pm | status: :depositing}

  # Failures: compensate instead of crashing
  def error({:error, :insufficient_funds}, %WithdrawMoney{}, %{process_manager_state: pm}) do
    {:continue, [%FailTransfer{transfer_id: pm.transfer_id, reason: "insufficient_funds"}], %{}}
  end

  def error({:error, _reason}, %DepositMoney{}, %{process_manager_state: pm}) do
    {:continue,
     [
       %RefundWithdrawal{account_id: pm.from, refund_id: pm.transfer_id, amount_cents: pm.amount_cents},
       %FailTransfer{transfer_id: pm.transfer_id, reason: "deposit_rejected"}
     ], %{}}
  end

  def error({:error, _reason}, _command_or_event, %{context: context}) do
    attempts = Map.get(context, :attempts, 0)

    if attempts < 3,
      do: {:retry, :timer.seconds(1), Map.put(context, :attempts, attempts + 1)},
      else: {:stop, :too_many_failures}
  end
end
```

How it executes, per event: `handle/2` returns commands, the commands are dispatched,
`apply/2` updates the state, the state is saved, the event is acknowledged. A crash before the
acknowledgement means the event is handled again.

Rules:

- **Commands it dispatches must be idempotent.** They can be sent twice. Derive their ids from
  the process id (`deposit_id: pm.transfer_id`) so the aggregate recognises a repeat.
- **Always define `error/3`.** The default stops the process manager, the supervisor restarts
  it, and it fails on the same event again. Decide per error: compensate, retry a bounded
  number of times, or stop and alert.
- **Every failure path has a compensation.** There is no rollback across aggregates. Write
  down, for each step, what undoes the previous steps.
- **Always reach `{:stop, id}`.** An instance that never stops keeps its state forever. Give
  every process a terminal event for success and for failure.
- **State is JSON.** Derive `Jason.Encoder`, keep it small, and expect atoms to come back as
  strings after a restart. Match on strings or restore them with a `JsonDecoder`.
- **Route on a correlation value that is in every event of the process** (`transfer_id`).
  Events need to carry it.
- **Use `{:start!, id}` and `{:continue!, id}`** when a duplicate start or an event for an
  unknown instance is a bug you want to hear about in `error/3`.
- **No timers.** For "cancel if not paid in 30 minutes", schedule an Oban job when the process
  starts that dispatches an `ExpireX` command. The aggregate ignores it if the process already
  finished.
- The name is permanent, like any handler's.

## Process manager or Oban?

| Situation | Use |
| --- | --- |
| Several aggregates in the same context must each take a step, with compensation | Process manager |
| One reaction to one event, possibly with an external call and retries | Event handler that enqueues an Oban job |
| A deadline or delay | Oban scheduled job that dispatches a command |
| A process that crosses contexts | Integration events between contexts, each context doing its part. Do not let a process manager dispatch into another context's aggregates |
| Long-running external API workflow (minutes, rate limits) | Oban workers. Process managers should stay fast |

## Common mistakes

- Renaming a projector or handler module whose name is `__MODULE__`.
- Business rules in a projector ("ignore deposits under 1 cent").
- A projector that queries another read model which has not processed the same event yet.
- Sending email straight from a handler, then rebuilding.
- `:skip` as the default error strategy for a projector.
- A process manager without `error/3`, or with no terminal event.
- Making every projector `:strong`.
- Letting another context read a projection table directly.

## References

- Event handlers: https://hexdocs.pm/commanded/events.html
- Process managers: https://hexdocs.pm/commanded/process-managers.html
- Read model projections: https://hexdocs.pm/commanded/read-model-projections.html
- Ecto projections usage: https://hexdocs.pm/commanded_ecto_projections/usage.html
- EventStore subscriptions: https://hexdocs.pm/eventstore/subscriptions.html
