---
description: Design how a feature or change should be placed across bounded contexts - ownership, dependency direction, sync versus async - without writing code.
argument-hint: <feature or change description>
---

Design, but do not implement: **$ARGUMENTS**

Delegate to this plugin's `architecture-engineer` agent (`elixir-architect:architecture-engineer`
in Claude Code). If subagents are not available, do the work yourself and load the skills named
below (`elixir-architect:<skill>`).

If no feature was described, ask what to design.

This is a read-only task. Do not create, edit or delete files.

Produce an **Architecture read** with these parts:

1. **The request**, restated in one or two sentences, with any assumption made explicit.
2. **Contexts involved**: which existing apps own the data and rules, found by reading the
   code. Use `ddd` when ownership is unclear or a new context might be needed, and justify a
   new one in domain terms.
3. **Dependency direction** between the apps (`modular-monolith`), as a small diagram. Say
   whether the obvious design would create a cycle and how this design avoids it.
4. **Each interaction**: synchronous public API call or asynchronous Oban job or integration
   event (`oban-messaging`), with a one-line reason. For new public functions give the
   signature and return type. For new events give the name, version and payload.
5. **Data and consistency**: which transaction each write belongs to, what is eventually
   consistent, and what happens on retry or partial failure.
6. **Security and privacy**: where access is authorised, which personal data is touched, and
   whether any of it would enter job args, events or logs.
7. **Event sourcing**, only if the feature touches an event-sourced context or the user asks
   for it (`event-sourcing`): commands, events, aggregate, projections, and whether event
   sourcing is justified.
8. **Risks and alternatives**: the anti-patterns the naive version would fall into, and one
   alternative design with the trade-off.
9. **Implementation steps**, ordered, small enough to review one by one.

Then stop and ask for confirmation or changes. Do not start implementing.
