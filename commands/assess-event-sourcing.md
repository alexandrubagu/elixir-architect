---
description: Decide whether a bounded context or feature should be event sourced, and if so sketch its commands, events, aggregates and projections.
argument-hint: <context or feature to assess>
---

Assess event sourcing for: **$ARGUMENTS**

Delegate to this plugin's `architecture-engineer` agent (`elixir-architect:architecture-engineer`
in Claude Code). If subagents are not available, do the work yourself.

If nothing was named, ask which context or feature to assess.

This is a read-only task. Do not create, edit or delete files.

Load the `elixir-architect:event-sourcing` skill and follow its "Decide first" section:

1. Describe the context as it is: what it owns, how it is stored today, who reads it.
2. Go through the reasons for and against event sourcing it and say which apply here, with
   evidence from the code or the request. Ask the user about anything only they know: is the
   history itself a requirement, how much staleness is acceptable, has the team run an
   event-sourced system before.
3. Give a clear recommendation: event source it, use separate read models without event
   sourcing, or stay with plain Ecto. State the costs the recommendation brings.
4. If the recommendation is to event source, sketch:
   - aggregates and the invariant each protects
   - commands and the events they produce, in business language
   - read models and which callers need them strongly consistent
   - process managers, if a process spans aggregates
   - integration events for other contexts
   - personal data: each field classified, and the erasure strategy
     (read the skill's `references/pii-and-erasure.md`)
   - how existing data would be migrated
5. If the recommendation is not to, describe the simpler design that meets the need.

Then stop and ask for confirmation before any implementation.
