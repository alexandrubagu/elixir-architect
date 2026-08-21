---
name: modular-monolith
description: Dependency-boundary rules for mapping DDD bounded contexts onto Umbrella apps — context ownership of domain and persistence, public API modules, allowed/forbidden dependency directions, avoiding cross-context Ecto coupling. Use when deciding which app owns a piece of logic or data, defining or reviewing a context's public API boundary, or checking whether a dependency between two apps is legitimate.
---

# Modular monolith house rules

This is the synthesis skill: `ddd` decides *what the contexts are*, `umbrella-architecture` explains *how umbrella apps work*; this skill is the concrete rulebook for how this project's contexts sit on top of that mechanism.

## Mapping rule

One bounded context = one primary umbrella app (`orders`), optionally plus a thin, purely-adapter app if the team wants web concerns physically separated from domain logic (`orders_web` holding only the Phoenix endpoint/router/controllers/LiveViews, depending on `orders` for everything else). Don't split web out by default — only when it earns its keep (e.g. the domain app needs to be usable/testable with zero Phoenix in the dependency tree).

## Ownership

- A context's Ecto schemas, migrations, and `Repo` access are private to that app. No other app imports `Orders.Schemas.*`, builds an `Ecto.Query` against a table `orders` owns, or calls `Repo.get/2` on one of its schemas.
- Every table has exactly one owning app. If a feature seems to need two contexts to both write to the same table, that's a sign either the table should be split, one context should own it and expose a function for the other to call, or the boundary itself is drawn wrong — resolve with `ddd` before writing code.
- A context exposes exactly one small public API module (the classic Phoenix "context module" — `Orders`, `Billing`), whose public functions are the *entire* cross-app surface. Everything else in the app (`Orders.Schemas`, `Orders.Internal`, query modules, workers not meant for outside use) is implementation detail and off-limits to other apps.
- Every module in a context lives under that context's own namespace (`Orders.*`, never a bare `LineItem` or another context's prefix) — this is the "Namespace Trespassing" anti-pattern from `elixir`, and here it's also how you can tell at a glance which app owns a piece of code.
- A context's public API module is a real contract, not a passthrough: its function signatures shouldn't just mirror its Ecto schema's fields — that leaks internal storage shape as a de facto contract and breaks every caller the moment the schema changes.
- Treat a breaking change to a public API function's signature or return shape like a breaking change to any dependency: keep the old signature working through a migration window rather than reshaping it out from under existing callers.

## What's allowed to be shared

- A purely infrastructural app with no domain logic — e.g. one that owns the `Ecto.Repo` connection and the Oban jobs-table migration (mirrors the `persistence` app in github.com/alexandrubagu/oban_test_umbrella/tree/main/apps/persistence). Every context app may depend on it. A single shared Postgres instance is fine at first, but as contexts grow, one context's query/connection-pool load can start starving the others — mitigate with per-context schema ownership (already required) and, if pressure appears, a separate `Ecto.Repo`/pool per heavy context against the same physical database, before reaching for a fully separate database.
- A tiny, genuinely universal value-object library (`Money`, `EmailAddress`) with zero business rules and zero context-specific branching. The moment it grows an `if context == :billing` or accumulates validation that's really one context's business rule, it's stopped being a value-object library and become a smuggled shared kernel — split it back out.
- Nothing else. If you find yourself wanting a `common` or `shared` app for "logic used by two contexts," that's almost always duplicated domain logic wearing a disguise — see `ddd`'s Shared Kernel entry and treat it as a smell requiring explicit justification, not a default.

## Dependency direction

- Draw the dependency graph before writing code: arrows point from the app that *needs* a capability to the app that *owns* it.
- No cycles, ever, between context apps. If `orders` needs something from `billing` and `billing` needs something from `orders`, that's not two contexts calling each other — it's a sign the boundary is wrong, or one of the two relationships should become asynchronous (`oban-messaging`) so the "return" direction isn't a live call at all.
- Infra apps (persistence, telemetry, shared value objects) sit at the bottom of the graph and depend on nothing context-specific; context apps depend downward on infra, never sideways-and-back on each other.

## Mechanically checking a dependency is legitimate

- `mix xref graph --format cycles` (root or per-app) — any cycle involving two context apps is a hard fail.
- `mix xref graph --sink billing` / `--source billing` — inspect exactly who billing depends on and who depends on billing; compare against the intended graph.
- Grep for cross-app schema/query references: another app's `Ecto.Query`, `Repo.get`, `Repo.all`, or `alias`/`import` naming a schema module that isn't its own.
- Optional tooling: the `boundary` hex package can enforce these rules at compile time (explicit allowed-dependencies list per app, compiler errors on violation) if the team wants automated enforcement beyond code review — mention it as an option, don't assume it's installed.

## Modular monolith vs. microservices

Default to the modular monolith described here — not because microservices are wrong, but because most of what they buy you (team-level release autonomy, per-capability scaling) is available here too, without paying for a distributed system (service discovery, network partitions, distributed tracing, per-service on-call) before you actually need it.

Reconsider a context's placement — actually extract it into a separate service, via the escape hatch in `umbrella-architecture` — when several of these are true at once, not just one:
- it has a genuinely distinct scaling profile or tech-stack need from the rest of the app (not just "it's popular")
- a dedicated team owns it exclusively and wants an independent release cadence, backed by real investment in the DevOps/observability maturity that requires
- its **change coupling** with the rest of the app is already low: check how often its commits land together with another context's — a context that consistently changes independently is a real extraction candidate; a context that never changes without also touching two or three others means the *boundary*, not the deployment unit, is wrong, and extracting it would just turn an in-process coupling problem into a network one

Don't extract preemptively "for scale" — the umbrella already gives every context its own supervision tree, its own Oban queues, and enforced boundaries; extraction is warranted by organizational/operational need, not code volume.

## Forbidden pattern → fix

| Forbidden | Fix instead |
|---|---|
| App B calls `Orders.Schemas.LineItem` directly | Add a function to `Orders`'s public module that returns what B actually needs |
| Two apps both migrate/write the same table | One app owns the table; the other calls its public API, or the write moves to an Oban job the owner processes |
| A `shared` app with per-context `case` branches | Split the branches back into each owning context; keep `shared` to true value objects only |
| Bidirectional `in_umbrella` deps between two context apps | Invert one direction, or replace one direction with an async Oban event |
| Reading another app's config to infer its internal state | Call its public API function instead — config isn't a contract |
| Cross-context reporting/dashboard needs to join two contexts' data | Build a read-model/projection in the consuming context, populated by consuming the owning context's published domain events — never query the other context's tables directly |

## References

- Modular monolith paradigm (adoption steps, fitness functions, risks): https://github.com/athola/claude-night-market/blob/master/plugins/archetypes/skills/architecture-paradigm-modular-monolith/SKILL.md
- Microservices paradigm (when it fits, when it doesn't): https://github.com/athola/claude-night-market/blob/master/plugins/archetypes/skills/architecture-paradigm-microservices/SKILL.md
- API design principles (public contract discipline): https://github.com/wshobson/agents/blob/main/plugins/backend-development/skills/api-design-principles/SKILL.md
- CQRS implementation (read-model/projection pattern): https://github.com/wshobson/agents/blob/main/plugins/backend-development/skills/cqrs-implementation/SKILL.md
