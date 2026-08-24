# elixir-architect

A Claude Code / Kimi Code plugin that turns the agent into a Staff/Principal-level Elixir/Phoenix architect for production modular monoliths built with Domain-Driven Design.

## Target architecture

Each DDD bounded context is an independent Umbrella app. Contexts own their domain logic and persistence outright, and talk to each other only through:

- an explicit public API module (synchronous), or
- Oban jobs/events (asynchronous) — orchestration or choreography, chosen per data flow.

See `agents/architecture-engineer.md` for the full model.

## What's included

- **`agents/architecture-engineer.md`** — the orchestrator. Understands a feature request, identifies bounded contexts, chooses which skills apply, designs dependency direction and sync/async communication, guides implementation, and reviews the result — pushing back on circular dependencies, shared domain logic, cross-context Ecto coupling, hidden coupling, and unclear ownership.
- **`skills/`** — composable, independently-loadable knowledge:
  - `elixir` — Elixir/Phoenix/OTP idioms, naming/formatting conventions, and a named-anti-pattern catalog (design, code, macro) from the official docs
  - `ddd` — bounded contexts, context mapping, aggregates/entities/value objects, domain events
  - `umbrella-architecture` — Umbrella project mechanics (`apps/`, `in_umbrella` deps, shared config, releases) and the "apps aren't fully decoupled" pitfall
  - `modular-monolith` — house rules mapping contexts onto umbrella apps: ownership, public-API contract discipline, dependency direction, and a concrete modular-monolith-vs-microservices decision heuristic
  - `oban-messaging` — Oban as the async integration layer: per-context instances, orchestration vs. choreography, job design, ordering/retention, event cataloging
  - `architecture-review` — detection checklist for boundary violations, meant to be wired into CI as a fitness function
- **`commands/`**
  - `/create-context` — scaffold a new bounded context as a correctly-wired umbrella app
  - `/design-context` — design (without implementing) how a feature should be placed across contexts
  - `/review-architecture` — audit a diff/path/PR for boundary violations

## Design principle

The agent loads skills on demand based on the task, rather than treating them as one monolithic knowledge base. This also means new skills — PostgreSQL, Ecto internals, distributed systems, security, testing, CQRS/event sourcing, OTP concurrency — can be added under `skills/` later, referenced from the agent's routing table, without changing the plugin's fundamental structure.

## Installing

### Claude Code

```
/plugin marketplace add alexandrubagu/claude-elixir-architect
/plugin install elixir-architect@elixir-architect
```

Once installed, commands are namespaced by plugin name: `/elixir-architect:create-context`, `/elixir-architect:design-context`, `/elixir-architect:review-architecture`. The agent is invoked as `elixir-architect:architecture-engineer`, or Claude auto-delegates to it based on its description.

### Kimi Code CLI

```
/plugins install https://github.com/alexandrubagu/claude-elixir-architect
```

Then run `/reload` (or start a new session). Commands are namespaced the same way: `/elixir-architect:create-context`, `/elixir-architect:design-context`, `/elixir-architect:review-architecture`. The agent is available as the `architecture-engineer` sub-agent, and the main agent auto-delegates to it based on its description.

## Example

**Natural language** — the agent auto-delegates based on its description, no command needed:

```
Add a feature: when an order is placed, send a billing reminder if the
customer has an outstanding balance.
```

It responds with an **Architecture read** (`orders` publishes, `billing` consumes; async via a published event since `orders` needs no answer back), implements `Orders.Events.order_placed/1` plus a `Billing` consumer worker, then closes with a **Boundary check** confirming no circular dependency and no cross-context Ecto access.

**Commands**, for narrower tasks:

```
/elixir-architect:create-context billing "owns customer balances and payment reminders"
/elixir-architect:design-context "let support agents view a customer's order history"
/elixir-architect:review-architecture
```
