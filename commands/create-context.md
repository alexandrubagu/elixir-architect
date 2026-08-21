---
description: Scaffold a new DDD bounded context as an independent, correctly-wired Umbrella app.
argument-hint: <context-name> [one-line description of what it owns]
allowed-tools: Agent, Read, Grep, Glob, Bash, Edit, Write, Skill, TodoWrite
---

Use the Agent tool with `subagent_type: architecture-engineer` to scaffold a new bounded context: **$ARGUMENTS**

The subagent should, in order:

1. Confirm this genuinely warrants a new bounded context (distinct ubiquitous language / ownership / rate of change — not just a convenient place to put code) using the `ddd` skill. If it looks like it belongs inside an existing context instead, say so and stop before scaffolding.
2. Using `umbrella-architecture`, create the new app under `apps/<context_name>` (`mix new apps/<context_name> --sup`), with `mix.exs` correctly pointed at the shared `build_path`/`config_path`/`deps_path`/`lockfile`.
3. Using `modular-monolith`, set up:
   - a single public API module (`<ContextName>`) as the only intended cross-app entry point
   - private schema/query modules that stay internal to the app
   - an explicit, minimal `deps()` list — only `in_umbrella: true` on infra apps (e.g. a shared `persistence` app) or other contexts it deliberately depends on, never a bidirectional dependency
4. If this context needs to talk to existing contexts, use `oban-messaging` to decide sync-API vs. async-Oban for each direction, and wire the chosen approach (including its own named Oban instance/queues if async is involved).
5. Close with the agent's standard **Architecture read** / **Boundary check** summary, explicitly noting the dependency direction between the new app and every existing app it touches.

Ask before scaffolding if the context name, its owned data, or its relationship to an existing context is ambiguous from "$ARGUMENTS" alone.
