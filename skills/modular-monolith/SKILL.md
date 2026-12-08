---
name: modular-monolith
description: Rules for an Elixir modular monolith where each DDD bounded context is an umbrella app - data ownership, public API design, allowed dependency directions, what may be shared, sync versus async between contexts, cross-context reads and reporting, enforcement in CI, and when to extract a service. Use when deciding which app owns a piece of logic or data, designing or changing a context's public API, checking whether a dependency between two apps is legitimate, needing data from another context, or asked "should this be a microservice?".
---

# Modular monolith rules

`elixir-architect:ddd` decides what the contexts are.
`elixir-architect:umbrella-architecture` explains how umbrella apps work. This skill is the
rulebook for how contexts sit on that mechanism and talk to each other.

## The five rules

1. **One context, one app.** A bounded context is one umbrella app (`orders`), optionally with
   a thin adapter app for the web layer (`orders_web` or one shared `shop_web`).
2. **A context owns its data.** Its schemas, tables, migrations and queries are private. No
   other app reads or writes them, through Ecto or raw SQL.
3. **One public door.** Other apps call only the context's public API module (`Orders`) and
   consume only its published integration events. Everything else is internal.
4. **Dependencies point one way.** From the app that needs a capability to the app that owns
   it. Never both ways, never in a cycle.
5. **Enforced by tooling.** A rule that only lives in review erodes one shortcut at a time.

## How to use this skill

- Placing a feature: answer "who owns the data and the rule?" (Ownership), then "who needs
  whom?" (Dependency direction), then "sync or async?" for each arrow.
- Designing a public API: use "Public API design".
- Needing another context's data: use "Getting data across contexts".
- Reviewing: hand over to `elixir-architect:architecture-review`.

## Ownership

- Every table has exactly one owning app. If a feature needs two contexts to write the same
  table, either one owns it and exposes a function, or the table is two concepts and should be
  split, or the boundary is wrong. Resolve it with `elixir-architect:ddd` before writing code.
- Every business rule has exactly one home. The same validation or calculation in two contexts
  means one of them should be asking the other.
- Cross-context references are ids. No foreign-key constraint across context tables, no
  `belongs_to` pointing at another app's schema, no join across the boundary.
- Every module lives under its context's namespace (`Orders.*`).

Make ownership physical in Postgres so it does not depend on discipline alone:

```elixir
# One Postgres schema per context
defmodule Orders.Schemas.Order do
  use Ecto.Schema
  @schema_prefix "orders"
  schema "orders" do
    # ...
  end
end

# In the migration
execute "CREATE SCHEMA IF NOT EXISTS orders", "DROP SCHEMA IF EXISTS orders"
create table(:orders, prefix: "orders") do
  # ...
end
```

For stronger isolation, give each context its own database role with rights on its own schema
only, and its own `Ecto.Repo` using that role. A cross-context query then fails at the
database instead of in review.

## Public API design

The public module is a contract. Design it like the API of a library that other teams depend
on.

```elixir
defmodule Orders do
  @moduledoc """
  Public API of the Orders context. Other apps may call only this module.
  """

  alias Orders.{Checkout, OrderSummary, Queries}

  @doc "Places an order for the scope's customer."
  @spec place_order(Scope.t(), map()) ::
          {:ok, OrderSummary.t()} | {:error, :empty_cart | :credit_limit_exceeded | Ecto.Changeset.t()}
  def place_order(scope, params), do: Checkout.place(scope, params)

  @doc "Summary of one order, or `{:error, :not_found}` if it is not visible to the scope."
  @spec fetch_order_summary(Scope.t(), Ecto.UUID.t()) :: {:ok, OrderSummary.t()} | {:error, :not_found}
  def fetch_order_summary(scope, order_id), do: Queries.fetch_summary(scope, order_id)
end
```

- **Return contract types, not schemas.** Return a plain struct or map defined for the purpose
  (`Orders.OrderSummary`). Returning `%Orders.Schemas.Order{}` exposes every column and
  association, and callers will depend on all of them.
- **Take ids and plain data.** Never accept another context's struct.
- **Authorise inside.** Take the caller's scope (Phoenix 1.8 convention) and enforce access in
  the context. The web layer and other contexts must not be trusted to have checked.
  Return `:not_found` rather than `:forbidden` for resources the caller may not know exist.
- **Name functions in business language.** `place_order/2`, `cancel_order/3`, not
  `create/1`, `update/2`.
- **Document errors as part of the contract.** A closed set of error atoms in the `@spec`.
- **Keep it small.** Each public function is a promise. Add one when a caller needs it, not in
  advance.
- **Change it compatibly.** Add functions and optional keys freely. To change a signature or
  return shape, add the new function, migrate callers, then remove the old one. All callers
  are in the same repository, so do it in one pull request when you can.
- **No `Repo`, `Ecto.Query` or changeset leaking out** beyond an `Ecto.Changeset` returned for
  form errors to the context's own web layer.

## What may be shared

| Shared thing | Allowed | Condition |
| --- | --- | --- |
| Infrastructure app (`persistence`: the `Ecto.Repo`, the Oban migration, telemetry setup) | Yes | Contains no business rule and no context-specific branch |
| Universal value objects (`Money`, `EmailAddress`) | Rarely | Rule-free, stable, and really the same concept everywhere |
| A `common`, `shared` or `core` app with "logic used by two contexts" | No | It is duplicated domain logic in disguise. Give it an owner |
| Another context's schema, query or changeset | No | Call its public API |

A shared connection pool couples contexts under load: one context's slow queries can starve
the others. When that shows up, give the heavy context its own `Ecto.Repo` and pool against the
same database before considering a separate database.

## Dependency direction

- Draw the graph before writing code. Arrows go from the app that needs to the app that owns.
- Infrastructure apps are at the bottom and depend on no context.
- Web apps are at the top. No context depends on a web app.
- If A needs B and B needs A, pick one:
  1. Make one direction asynchronous: B publishes an integration event and A reacts.
  2. Pass the data in: the caller that knows both fetches from one and hands it to the other.
  3. Merge them. Two contexts that cannot work without each other are one context.

## Sync or async

| Situation | Use |
| --- | --- |
| The caller needs the answer to continue, and it must be current | Synchronous call to the public API |
| The caller must fail if the other side refuses (a hard precondition) | Synchronous call |
| A side effect in another context that the caller does not wait for | Asynchronous, Oban job |
| Several contexts react independently to the same fact | Asynchronous, integration event |
| It must survive a crash, a deploy, or a slow external system | Asynchronous, Oban job |
| Both must commit or neither | They are one aggregate in one context, or you need a saga with compensation. There is no cross-context transaction |

A synchronous call does not take part in the callee's internal transaction in any way the
caller may rely on. If two writes in two contexts must both happen, write one and enqueue the
other in the same database transaction (see `elixir-architect:oban-messaging`).

## Getting data across contexts

In order of preference:

1. **Ask the owner.** Call its public API. Add a batch function
   (`Orders.list_order_summaries(scope, ids)`) instead of calling in a loop.
2. **Carry it in the event.** If consumers always need two more fields, put them in the
   integration event's payload.
3. **Keep a local read model.** The consuming context stores its own copy of the fields it
   needs, updated from the owner's integration events. Use this for reporting, search and
   dashboards that combine contexts.

A read model is eventually consistent. Decide up front how it is first filled and how it is
rebuilt after a bug: a backfill function on the owner's public API, or a replay of retained
events. Never use it for an authorisation or money decision that must be current. Ask the
owner synchronously for those.

Never: query the other context's tables, join across schemas, or read through a database view
that the owner does not publish as a contract.

## Enforcement

From cheapest to strongest. Use at least the first three.

1. **Declared dependencies only.** `mix compile --warnings-as-errors`, and each context's
   tests run from its own directory (`cd apps/orders && mix test`), so a call into an
   undeclared app fails the build.
2. **No cycles inside an app.** `mix xref graph --format cycles --label compile-connected`
   in each app. Mix already rejects cycles between apps.
3. **Boundary script.** `elixir-architect:architecture-review` ships a script that flags
   bidirectional dependencies, calls into another context's internals, and references to
   undeclared apps.
4. **Compile-time boundaries.** The `boundary` library checks calls against declared `deps`
   and `exports` and emits compiler warnings. It works per Mix project; verify its behaviour in
   your umbrella before relying on it, and say so when proposing it.
5. **Database roles.** One Postgres schema and role per context, as above.
6. **Contract tests.** The owning context tests its public functions and integration-event
   payloads against the documented shapes, so a breaking change fails in the owner's suite.

## Forbidden pattern and fix

| Forbidden | Fix |
| --- | --- |
| `Billing` aliases `Orders.Schemas.Order` or calls `Orders.Queries` | Add what Billing needs to `Orders`' public module |
| Two apps migrate or write the same table | One owns it, the other calls its API or sends it an event |
| `belongs_to :order, Orders.Schemas.Order` in another app | Store `order_id` as a plain field |
| A `shared` app with `case context do` branches | Move each branch to its owning context |
| Bidirectional `in_umbrella` dependencies | Make one direction asynchronous, or merge |
| Reading another app's `Application.get_env` | Call its public API |
| A report joins two contexts' tables | A read model in the reporting context, fed by events |
| Web layer calls `Repo` or a context's internal module | Call the public API |
| Public function returns an Ecto schema with associations | Return a contract struct |

## Monolith or service

Default to the modular monolith. It gives independent models, separate supervision trees,
separate queues and enforced boundaries without the cost of a distributed system.

Extract a context into a service only when several of these are true together:

- It has a different scaling or runtime profile that a separate release of the same umbrella
  cannot satisfy.
- A dedicated team owns it and needs an independent release cadence, and the organisation
  already operates distributed systems well (tracing, on-call, contract versioning).
- Its change coupling is low: its commits rarely land together with another context's. If
  they land together more than half the time, the boundary is wrong, and extraction turns an
  in-process coupling problem into a network one.
- It needs no transaction with the rest. Anything that must stay atomically consistent with
  another context cannot be split without a saga, idempotent messaging and reconciliation,
  which is a permanent operating cost.

Extraction is cheap exactly when the rules above were followed: the public API becomes a
network API, integration events move to a broker, and nothing else changes. The same signal
works in reverse: two services that always change together should be merged.

## Example prompts

- "Support agents need to see a customer's order history. Where does that go?"
- "Billing needs the order total. Can it just query the orders table?"
- "Design the public API of the Inventory context."
- "Orders and Billing depend on each other. How do I break the cycle?"
- "We need a revenue dashboard across Orders, Billing and Shipping."
- "Should we split Notifications into a microservice?"

## References

- Phoenix contexts: https://hexdocs.pm/phoenix/contexts.html
- Phoenix scopes: https://hexdocs.pm/phoenix/scopes.html
- `mix xref`: https://hexdocs.pm/mix/Mix.Tasks.Xref.html
- `boundary`: https://hexdocs.pm/boundary/Boundary.html
- Ecto query prefixes (Postgres schemas): https://hexdocs.pm/ecto/multi-tenancy-with-query-prefixes.html
- Reference modular monolith in another stack: https://github.com/kgrzybek/modular-monolith-with-ddd
