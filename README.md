# elixir-architect

A Claude Code plugin that turns Claude into a Staff/Principal-level Elixir/Phoenix architect for production modular monoliths built with Domain-Driven Design.

## Target architecture

Each DDD bounded context is an independent Umbrella app. Contexts own their domain logic and persistence outright, and talk to each other only through:

- an explicit public API module (synchronous), or
- Oban jobs/events (asynchronous).

See `agents/architecture-engineer.md` for the full model.

## What's included

- **`agents/architecture-engineer.md`** — the orchestrator. Understands a feature request, identifies bounded contexts, chooses which skills apply, designs dependency direction and sync/async communication, guides implementation, and reviews the result — pushing back on circular dependencies, shared domain logic, cross-context Ecto coupling, hidden coupling, and unclear ownership.
- **`skills/`** — composable, independently-loadable knowledge:
  - `elixir` — Elixir/Phoenix/OTP idioms
  - `ddd` — bounded contexts, context mapping, aggregates/entities/value objects
  - `umbrella-architecture` — Umbrella project mechanics (`apps/`, `in_umbrella` deps, config, releases)
  - `modular-monolith` — house rules mapping contexts onto umbrella apps: ownership, public APIs, dependency direction
  - `oban-messaging` — Oban as the async integration layer between contexts
  - `architecture-review` — detection checklist for boundary violations
- **`commands/`**
  - `/create-context` — scaffold a new bounded context as a correctly-wired umbrella app
  - `/design-context` — design (without implementing) how a feature should be placed across contexts
  - `/review-architecture` — audit a diff/path/PR for boundary violations

## Design principle

The agent loads skills on demand based on the task, rather than treating them as one monolithic knowledge base. This also means new skills — PostgreSQL, Ecto internals, distributed systems, security, testing, CQRS/event sourcing, OTP concurrency — can be added under `skills/` later, referenced from the agent's routing table, without changing the plugin's fundamental structure.

## References

- Elixir Umbrella Projects: https://elixir.hexdocs.pm/1.18.1/dependencies-and-umbrella-projects.html
- Umbrella + Oban reference implementation: https://github.com/alexandrubagu/oban_test_umbrella

## Installing

```
/plugin marketplace add alexandrubagu/claude-elixir-architect
/plugin install elixir-architect@elixir-architect
```

Once installed, commands are namespaced by plugin name: `/elixir-architect:create-context`, `/elixir-architect:design-context`, `/elixir-architect:review-architecture`. The agent is invoked as `elixir-architect:architecture-engineer`, or Claude auto-delegates to it based on its description.
