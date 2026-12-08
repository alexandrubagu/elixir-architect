---
name: oban-messaging
description: Reliable asynchronous work and messaging between bounded contexts with Oban - transactional enqueueing (outbox semantics), integration events with fan-out to several contexts, idempotent workers, retries, uniqueness, ordering, retention, per-context Oban instances and queues, testing and monitoring. Use when a feature needs background work or a cross-context reaction that must not be lost, when writing or reviewing an Oban worker, queue config or job insert, or when asked "how do I publish an event to another context?", "why did this job run twice?", "where did my job go?".
---

# Oban as the async integration layer

Oban stores jobs in Postgres, in the same database as the domain data. That one property is
why it is the messaging layer of this architecture: a job can be inserted in the same
transaction as the change that caused it, so the change and the message both happen or neither
does. No broker gives you that without an outbox.

Checked against Oban 2.24 (December 2026). Before 2.24 the pruner, cron and lifeline were
configured as `plugins: [{Oban.Plugins.Pruner, ...}]`; that form still works. Check `mix.lock`
and https://hexdocs.pm/oban/changelog.html before using a newer option.

## How to use this skill

- Background work inside one context: "Worker design" and "Reliability rules".
- One context must react to something in another: "Integration events".
- One context asks another to do something later: "Asking another context to do work".
- Setting up Oban in the umbrella: "Topology".
- A job ran twice, never ran, or ran out of order: "Troubleshooting".

## Reliability rules

1. **Enqueue in the transaction.** Insert the job in the same `Repo.transact/2` or `Ecto.Multi`
   as the domain write. Never enqueue from a process after the commit, and never before it.
2. **Workers are idempotent.** Oban delivers at least once. A job can run twice after a crash,
   a deploy or a timeout. Running it again must be harmless.
3. **Args are a JSON contract.** Ids and primitives only. In `perform/1` the keys are strings.
   Never an Ecto struct, a PID, or an atom the reader must know.
4. **No personal data or secrets in args.** Args are stored in plain text, kept until pruned,
   and shown in dashboards and error reports. Pass an id and load the data in the worker.
5. **Return the truth.** `{:error, reason}` or a raise to retry, `{:cancel, reason}` to stop
   for good, `{:snooze, period}` to try later. Never `:ok` after swallowing a failure.
6. **A discarded job is an incident.** It is a side effect that never happened. Alert on it.
7. **`Phoenix.PubSub` is not a messaging layer.** It is at-most-once and in-memory. Use it to
   refresh a LiveView, never to carry something that must happen.

## Topology

Each context has its own Oban instance, started in its own supervision tree, so a context's
queues can be paused, scaled and observed on their own.

```elixir
# apps/orders/lib/orders/oban.ex
defmodule Orders.Oban do
  use Oban, otp_app: :orders
end

# apps/orders/lib/orders/application.ex
def start(_type, _args) do
  Supervisor.start_link([Orders.Oban], strategy: :one_for_one, name: Orders.Supervisor)
end
```

```elixir
# config/config.exs
config :orders, Orders.Oban,
  repo: Persistence.Repo,
  queues: [orders_default: 10, orders_mailers: 5],
  pruner: [max_age: {7, :days}],
  lifeline: [rescue_after: {30, :minutes}]

config :billing, Billing.Oban,
  repo: Persistence.Repo,
  queues: [billing_default: 10, billing_events: 5],
  pruner: [max_age: {7, :days}],
  lifeline: [rescue_after: {30, :minutes}]

# config/test.exs
config :orders, Orders.Oban, testing: :manual
config :billing, Billing.Oban, testing: :manual
```

The infrastructure app runs the migration once: `Oban.Migration.up(version: 14)` (use the
version from the installation guide of the Oban release in `mix.lock`).

Things that are easy to get wrong:

- **Queue names are global to the jobs table.** Two instances that both run a queue called
  `default` on the same table compete for the same jobs. Prefix every queue with its context
  (`orders_default`, `billing_events`).
- **Pruning is table-wide.** The pruner deletes finished jobs by age regardless of queue, so
  the shortest `max_age` configured by any instance wins. Use the same value everywhere. The
  default is 60 seconds, which removes the evidence before anyone can look at it.
- **Rescue orphans.** Enable the lifeline so jobs left `executing` by a node that died are
  retried. Set `rescue_after` longer than your longest job.
- **Size the pool.** Every queue's concurrency draws on the shared Repo pool. The sum of
  concurrent jobs plus web traffic must fit `pool_size`.
- For hard isolation give a context its own `prefix:` (a separate jobs table in its own
  Postgres schema). Other contexts then cannot insert into its queues, so integration goes
  through its public API only.

One Oban instance for the whole umbrella, with per-context queues, is a legitimate simpler
setup. Choose it when no context needs to be paused or scaled apart from the others.

## Worker design

```elixir
defmodule Orders.Workers.SendConfirmation do
  use Oban.Worker,
    queue: :orders_mailers,
    max_attempts: 5,
    unique: [period: {10, :minutes}, keys: [:order_id]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"order_id" => order_id}}) do
    case Orders.Confirmations.deliver(order_id) do
      :ok -> :ok
      {:error, :order_not_found} -> {:cancel, :order_not_found}
      {:error, :mailer_unavailable} -> {:snooze, {1, :minute}}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl Oban.Worker
  def timeout(_job), do: :timer.seconds(30)
end
```

Enqueue it with the domain write:

```elixir
def place(scope, params) do
  Ecto.Multi.new()
  |> Ecto.Multi.insert(:order, Order.place_changeset(scope, params))
  |> Orders.Oban.insert(:confirmation, fn %{order: order} ->
    Orders.Workers.SendConfirmation.new(%{order_id: order.id})
  end)
  |> Persistence.Repo.transact()
end
```

- Keep `perform/1` thin: match the args, call one context function, map the result.
- One job does one thing. A job that sends an email and charges a card cannot be retried
  safely after the first half succeeded.
- Make the side effect itself idempotent: an upsert, a state check before acting ("already
  confirmed"), or an idempotency key passed to the external API.
- `unique` only prevents duplicate inserts within its period. It does not stop two different
  jobs running at once, and without Oban Pro it is not backed by a database constraint.
  Treat it as an optimisation and keep the worker idempotent.
- Set `timeout/1` on anything that calls a network. Without it a hung call holds a queue slot
  forever.
- Choose `max_attempts` from the failure you expect. The default of 20 attempts with
  exponential backoff spans days.
- Decide retry versus cancel per error. Retrying a validation failure 20 times is noise.

## Integration events

Use this when a context announces a fact and other contexts react independently. The producer
does not know its consumers at compile time, and every consumer gets its own durable, retried
job.

**1. The contract.** The producer owns an envelope with a stable shape:

```elixir
defmodule Orders.IntegrationEvents do
  @moduledoc """
  Integration events published by Orders. These payloads are a public contract:
  add optional fields freely, never remove or repurpose one, publish a new
  version for a breaking change.
  """

  def order_placed(order, correlation_id) do
    %{
      "event_id" => Ecto.UUID.generate(),
      "type" => "orders.order_placed",
      "version" => 1,
      "occurred_at" => DateTime.to_iso8601(order.placed_at),
      "correlation_id" => correlation_id,
      "data" => %{
        "order_id" => order.id,
        "customer_id" => order.customer_id,
        "total_cents" => order.total_cents,
        "currency" => order.currency
      }
    }
  end

  @doc """
  Adds one job per subscriber to the multi. `build` receives the multi's
  changes so far and returns the event.
  """
  def publish(multi, name, build) when is_function(build, 1) do
    Orders.Oban.insert_all(multi, name, fn changes ->
      %{"type" => type} = event = build.(changes)

      for {worker, opts} <- subscribers(type) do
        Oban.Job.new(event, Keyword.put(opts, :worker, worker))
      end
    end)
  end

  defp subscribers(type) do
    :orders |> Application.get_env(:subscribers, %{}) |> Map.get(type, [])
  end
end
```

**2. The subscriptions.** The umbrella's root config is the composition root. It is the only
place that knows both sides, and it doubles as the event catalogue:

```elixir
# config/config.exs
config :orders, :subscribers, %{
  "orders.order_placed" => [
    {"Billing.Workers.OnOrderPlaced", queue: :billing_events, max_attempts: 10},
    {"Shipping.Workers.OnOrderPlaced", queue: :shipping_events, max_attempts: 10}
  ]
}
```

Workers are named as strings, so `orders` has no compile-time or runtime dependency on its
consumers and its tests run without them. Because the job is built with `Oban.Job.new/2`, the
options in the consumer's `use Oban.Worker` are not applied at insert: set `queue` and
`max_attempts` here.

**3. Publishing, in the producer's transaction:**

```elixir
Ecto.Multi.new()
|> Ecto.Multi.insert(:order, changeset)
|> Orders.IntegrationEvents.publish(:order_placed, fn %{order: order} ->
  Orders.IntegrationEvents.order_placed(order, correlation_id)
end)
|> Persistence.Repo.transact()
```

**4. Consuming, idempotently.** The consumer records the event id in the same transaction as
its own change, so a redelivery is a no-op:

```elixir
defmodule Billing.Workers.OnOrderPlaced do
  use Oban.Worker, queue: :billing_events

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"type" => "orders.order_placed", "version" => 1} = event}) do
    Billing.Invoicing.open_invoice_for_order(event["event_id"], event["data"])
  end
end

defmodule Billing.Invoicing do
  alias Billing.{Invoice, ProcessedEvent}
  alias Persistence.Repo

  def open_invoice_for_order(event_id, %{"order_id" => order_id} = data) do
    Repo.transact(fn ->
      case Repo.insert_all(ProcessedEvent, [%{event_id: event_id, handler: "open_invoice"}],
             on_conflict: :nothing
           ) do
        {0, _} -> {:ok, :already_processed}
        {1, _} -> data |> Invoice.for_order_changeset() |> Repo.insert()
      end
    end)
  end
end
```

`processed_events` has a unique index on `(event_id, handler)`. The consumer matches on `type`
and `version`, so an unknown version fails loudly instead of being half understood.

Contract rules:

- Minimal payload: ids, the fact, and the few values every consumer needs. A consumer that
  needs more calls the producer's public API with the id.
- Never publish the producer's internal structs or its internal domain events (see
  `elixir-architect:ddd`, domain versus integration events).
- `event_id` is generated once by the producer and is the consumer's idempotency key.
  `correlation_id` is carried through every job a request causes, and logged.
- Consumers must not rely on order between different events. If order matters for one entity,
  carry a per-entity `sequence` or `version` and let the consumer ignore stale events.

## Asking another context to do work

That is a command, not an event. Do not build another context's job yourself, because its
worker module and args are its internals. Call a function on its public API that enqueues its
own job:

```elixir
# Billing's public API
def request_refund(scope, order_id, reason) do
  %{order_id: order_id, reason: reason, requested_by: scope.user.id}
  |> Billing.Workers.IssueRefund.new()
  |> Billing.Oban.insert()
end
```

When caller and callee use the same `Ecto.Repo`, calling this inside the caller's
`Repo.transact/2` makes the insert part of the caller's transaction. When they use different
repos or databases it is not atomic: enqueue a job in your own queue that calls the other
context's API, and make that call idempotent.

## Ordering, scheduling, retention

- A queue with concurrency above 1 does not preserve order, and retries reorder anyway. For
  strict per-entity order, design the worker to be order-tolerant (compare a version) before
  reaching for a single-concurrency queue, which is a throughput ceiling.
- Recurring work uses the cron service (`cron: [crontab: [{"0 2 * * *", Billing.Workers.Close}]]`).
  It enqueues once per cluster. The worker still needs to be idempotent.
- The jobs table is not an event log. Jobs are pruned. If consumers may need to replay
  history, the producer keeps its own append-only table of integration events, or the context
  is event sourced (`elixir-architect:event-sourcing`).

## Testing

```elixir
use Oban.Testing, repo: Persistence.Repo

test "placing an order publishes orders.order_placed to billing" do
  {:ok, %{order: order}} = Orders.Checkout.place(scope, params)

  assert_enqueued queue: :billing_events,
                  args: %{"type" => "orders.order_placed", "data" => %{"order_id" => order.id}}
end

test "opening an invoice twice for the same event creates one invoice" do
  event = Orders.IntegrationEvents.order_placed(order, "corr-1")

  assert {:ok, _} = perform_job(Billing.Workers.OnOrderPlaced, event)
  assert {:ok, :already_processed} = perform_job(Billing.Workers.OnOrderPlaced, event)
end
```

- `testing: :manual` inserts jobs without running them, so tests assert on what was enqueued.
  `perform_job/3` runs a worker with args encoded and decoded as JSON, which catches atom-key
  and struct mistakes.
- Test every worker twice with the same args. That is the idempotency test.
- The producer has a contract test for each integration event's payload shape. Consumers build
  their test events with the producer's builder function, never by hand.

## Monitoring

- Attach `Oban.Telemetry.attach_default_logger/1` and export `[:oban, :job, :stop]` and
  `[:oban, :job, :exception]` to your metrics.
- Alert on: any job reaching `discarded`, queue depth or oldest `available` job age above a
  threshold, and retry rate per worker.
- Put Oban Web behind admin authentication. It shows job args.
- Log `correlation_id` and `event_id` in every worker so one request can be followed across
  contexts.

## Troubleshooting

| Symptom | Usual cause |
| --- | --- |
| Job ran twice | At-least-once delivery after a crash, deploy or timeout. The worker is not idempotent |
| Job never ran | Enqueued outside the transaction and the transaction rolled back, or the queue is not configured on any running node, or another instance with the same queue name took it |
| Job ran before the data existed | Enqueued before commit instead of in the transaction |
| `args` pattern does not match | Matching atom keys. Args have string keys in `perform/1` |
| Finished jobs disappear at once | Pruner left at its 60 second default |
| Jobs stuck `executing` after a deploy | No lifeline, or `rescue_after` shorter than the job |
| Duplicate jobs despite `unique` | Inserted outside the unique period, or a race. Uniqueness is best effort |
| Everything slow under load | Queue concurrency exceeds the Repo pool |

## Anti-patterns to flag

- A job enqueued after `Repo.transact/2` returns, or from a `Task`.
- Integration through `Phoenix.PubSub` or `send/2` for something that must happen.
- A context inserting a job for another context's worker module directly.
- Ecto structs, personal data or credentials in job args.
- A worker that returns `:ok` from a `rescue` or an `else` that hides the error.
- A non-idempotent worker with `max_attempts` above 1.
- One `default` queue shared by every context.
- A job used for a read the caller needs now. That is a synchronous public API call.
- Consumers subscribed to the producer's internal events or tables.

## Example prompts

- "When an order is placed, Billing should open an invoice. Wire it up."
- "Review this worker. Is it safe to retry?"
- "Shipping also needs to react to OrderPlaced. What changes?"
- "This job charged the customer twice. Find out why and fix it."
- "Set up Oban for a new `inventory` context."
- "How do I test that the event is published?"

## References

- Oban: https://hexdocs.pm/oban/Oban.html
- Workers and return values: https://hexdocs.pm/oban/Oban.Worker.html
- Unique jobs: https://hexdocs.pm/oban/unique_jobs.html
- Instance and database isolation: https://hexdocs.pm/oban/isolation.html
- Testing: https://hexdocs.pm/oban/testing.html
- Operational maintenance: https://hexdocs.pm/oban/operational_maintenance.html
- Transactional outbox pattern: https://microservices.io/patterns/data/transactional-outbox.html
