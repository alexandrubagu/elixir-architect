---
name: oban-messaging
description: Oban-based asynchronous communication between bounded contexts — per-context Oban instances on shared persistence infra, domain-event job design, idempotency, retries, and avoiding tight worker-to-worker coupling. Use when a feature needs cross-context communication that shouldn't be synchronous, or when writing/reviewing an Oban worker, queue, or job-enqueue call.
---

# Oban as the async integration layer

Reference implementation: github.com/alexandrubagu/oban_test_umbrella (see `apps/app_a`, `apps/app_b`, `apps/persistence`, and the diagram at `diagram/oban.drawio.png`). It demonstrates the mechanical wiring well; read the "hardening" notes below before copying its coupling choices verbatim.

## Reference topology (recommended default)

- A shared, purely infrastructural app (`persistence` in the reference repo) owns the `Ecto.Repo` and the Oban jobs-table migration (`Oban.Migration.up(version: ...)`). It has no domain logic.
- Every context app declares `{:persistence, in_umbrella: true}` and `{:oban, "~> 2.14"}`, then configures its **own named Oban instance** in the shared `config.exs`:

```elixir
config :orders, Oban,
  name: Orders.Oban,
  repo: Persistence.Repo,
  queues: [default: 10]

config :billing, Oban,
  name: Billing.Oban,
  repo: Persistence.Repo,
  queues: [default: 10]
```

- Each context starts its own instance in its own `Application.start/2`:

```elixir
def start(_type, _args) do
  children = [{Oban, Application.fetch_env!(:orders, Oban)}]
  Supervisor.start_link(children, strategy: :one_for_one, name: Orders.Supervisor)
end
```

One physical Postgres-backed job table, but each context gets its own supervisor, queues, and scaling/pause knobs — a context can be tuned or paused without touching another's throughput.

## Two integration patterns

**1. Direct job handoff (orchestration).** The producer enqueues a job addressed straight at the consumer's worker module:

```elixir
%{order_id: order.id}
|> Oban.Job.new(queue: :default, worker: Billing.Worker)
|> Oban.insert(Orders.Oban, ...)
```

Only acceptable for a deliberate, tightly-owned pipeline step, and only when:
- the producer declares an explicit `{:billing, in_umbrella: true}` dependency on the consumer, and
- the worker's `perform/1` argument shape is documented and versioned as that context's public contract (Open Host Service / Published Language — see `ddd`), the same way its public API module is.

⚠️ The reference repo's `app_a` does **not** declare a dependency on `app_b` in its `mix.exs`, yet `AppA.Worker` names `AppB.Worker` directly. It compiles anyway (umbrella apps share one `_build` path — see `umbrella-architecture`), which makes it a textbook example of hidden coupling, not a pattern to copy. Always add the declared dependency even when Elixir doesn't force you to.

**2. Event-style fan-out — choreography (preferred default for genuine cross-context integration).** The producing context enqueues a job on its **own** worker/queue whose only job is to publish a domain event — broadcast via `Phoenix.PubSub`, or recorded as a documented "integration event." Each interested context owns its own consumer worker that reacts independently, subscribing without the producer needing compile-time knowledge of who's listening:

```elixir
# Orders owns this — it doesn't know or care who's listening.
defmodule Orders.Events do
  def order_placed(order) do
    Phoenix.PubSub.broadcast(MyApp.PubSub, "orders:events", {:order_placed, order.id})
  end
end

# Billing owns this — it doesn't reference Orders.Worker or Orders' schemas.
defmodule Billing.OrderPlacedHandler do
  def handle({:order_placed, order_id}) do
    %{order_id: order_id} |> Oban.Job.new(queue: :default, worker: Billing.Worker) |> Oban.insert(Billing.Oban)
  end
end
```

This keeps every dependency arrow pointing at a *published contract*, not at another context's internal module, and lets a third consumer be added later without touching the producer at all.

Default to pattern 2. Reach for pattern 1 only when the relationship really is a tightly-owned pipeline (e.g., a context intentionally orchestrating a fixed sequence of steps it also owns conceptually), and say so explicitly when proposing it. These are the two standard event-driven topologies — orchestration vs. choreography — and a system is allowed to use both, decided per data flow rather than picking one globally.

## Job design rules

- Args are plain, JSON-serializable, versioned data — ids and primitives. Never an `Ecto` struct, internal schema, or atom private to another context.
- Workers must be idempotent: Oban retries on failure, so re-running `perform/1` with the same args must be safe (upserts, `unique` constraints, checked-before-acted invariants).
- Use `unique:` options to prevent duplicate enqueues where the same logical event could be published twice.
- Separate queues per context (and per concern within a context) so one noisy/slow queue can't starve another context's jobs.
- Test with `Oban.Testing` (`assert_enqueued/2`, `perform_job/2,3`) against the worker's public contract, not by asserting on internal side effects only.
- Include a correlation/causation id in job args (e.g. the originating `order_id`, or a generated request id threaded through) so a chain of jobs spanning multiple contexts can be traced end-to-end — without one, debugging a cross-context flow means guessing which jobs belong together.
- Oban's `discarded` state (a job that exhausted `max_attempts`) is this architecture's dead-letter queue. Monitor it — via `Oban.Telemetry` or Oban Web — and alert on it; a silently-discarded job is a cross-context side effect that quietly never happened.

## Ordering and retention

- Oban doesn't guarantee cross-job ordering within a queue beyond `scheduled_at`/priority — if a consumer genuinely needs events for the same aggregate processed in order, don't assume enqueue order is processing order; route them through a single queue with concurrency limited to 1 for that key, or partition by the aggregate id.
- Retention isn't automatic: configure `Oban.Plugins.Pruner` deliberately rather than leaving it at its default window. Completed/discarded job rows are your only built-in event history, and once pruned they're gone — if a consumer might ever need to replay further back than your retention window (see `modular-monolith`'s projection bootstrap note), keep a dedicated append-only event log table instead of relying on the jobs table as your history.

## Keep an event catalog

Maintain one lightweight doc/table listing every cross-context job/event: event name, owning context, payload shape, known consumers. This is what would have caught the reference repo's `AppA.Worker` → `AppB.Worker` hidden dependency before it shipped — a new consumer reaching for another context's worker without a listed contract is a review-time red flag, not an archaeology project.

## Anti-patterns to flag

- Enqueuing a job whose worker lives in another context without a declared `in_umbrella` dependency and a documented args contract.
- Passing an `Ecto` struct or another context's internal schema as job args.
- One shared Oban instance/queue for every context (couples their throughput and failure domains together).
- Using Oban for something that's actually a synchronous read the caller needs an immediate answer to — that belongs behind a public API call, not a job.
- Swallowing errors in `perform/1` (returning `:ok` regardless) instead of returning `{:error, reason}` and letting Oban's retry/backoff handle it.

## References

- Event store design (correlation/causation ids, small immutable payloads): https://github.com/wshobson/agents/blob/main/plugins/backend-development/skills/event-store-design/SKILL.md
