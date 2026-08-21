---
description: Design (without yet implementing) how a feature or change should be placed across bounded contexts — dependency direction, sync-vs-async, and any new context needed.
argument-hint: <feature or change description>
allowed-tools: Agent, Read, Grep, Glob, Bash, Skill, TodoWrite
---

Use the Agent tool with `subagent_type: architecture-engineer` to design (but not yet implement) the following feature/change: **$ARGUMENTS**

The subagent should work through its operating procedure only as far as a design, then stop and present it for confirmation before any code is written:

1. Restate the feature/change.
2. Identify which existing bounded contexts (umbrella apps) it touches, using `ddd` to resolve any ambiguity about ownership or whether a new context is warranted.
3. Propose the dependency direction between the apps involved (`modular-monolith`), called out explicitly — including a note if the naive design would create a cycle or bidirectional dependency, and what to do instead.
4. Decide, per direction of communication, synchronous public-API call vs. asynchronous Oban job/event (`oban-messaging`), with a one-line reason for each choice.
5. List any anti-patterns (circular deps, shared domain logic, cross-context Ecto coupling, hidden coupling, unclear ownership, etc.) the naive version of this feature would risk, and how the proposed design avoids them.

Present this as the **Architecture read** and stop — do not proceed to implementation (`elixir`/`umbrella-architecture` code changes) until the user confirms the design or asks for a revision.
