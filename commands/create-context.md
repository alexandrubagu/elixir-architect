---
description: Scaffold a new DDD bounded context as a correctly wired umbrella app, after checking that it deserves to be one.
argument-hint: <context-name> [what it owns, in one sentence]
---

Scaffold a new bounded context: **$ARGUMENTS**

Delegate to this plugin's `architecture-engineer` agent (`elixir-architect:architecture-engineer`
in Claude Code). If subagents are not available, do the work yourself following the same steps
and load the skills named below (`elixir-architect:<skill>`).

If no context name was given, or it is unclear what the context owns or how it relates to the
existing apps, ask before creating anything.

Steps, in order:

1. Inspect the umbrella: `ls apps/`, each app's `in_umbrella` dependencies, and the existing
   infrastructure app, Repo and Oban setup. Follow the conventions already in use.
2. With the `ddd` skill, confirm this is a real bounded context (its own language, rules,
   ownership or consistency needs). If it belongs inside an existing context, say so and stop.
   Write a short context canvas.
3. With `umbrella-architecture`, create the app from inside `apps/` (`mix new <name> --sup`)
   and check its four shared paths. Add only the `in_umbrella` dependencies it needs. No
   cycles.
4. With `modular-monolith`, add:
   - the public API module (`<ContextName>`) with a `@moduledoc` stating it is the only entry
     point, and no functions that nothing calls yet
   - an internal namespace for schemas and queries
   - its own Postgres schema prefix for its tables, if the project uses per-context schemas
5. Only if the context needs background work or integration events, use `oban-messaging` to
   add its Oban facade, queues prefixed with the context name, and test configuration.
6. If the user asked for an event-sourced context, use `event-sourcing`: first state whether
   event sourcing is justified for it, and proceed only if it is or the user confirms.
7. Add the app to the `applications` of the releases that should run it.
8. Verify: `mix compile --warnings-as-errors`, then `cd apps/<name> && mix test`.

Finish with the agent's **Architecture read** and **Boundary check**, stating the dependency
direction between the new app and every app it touches. Do not commit unless asked.
