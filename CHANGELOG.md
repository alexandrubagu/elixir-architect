# Changelog

## 0.2.1 - 2026-12-08

### Removed

- Kimi Code support: `kimi.plugin.json` and the Kimi install and usage notes are gone, along with the
  "Other agents" install note. The plugin targets Claude Code only.

## 0.2.0 - 2026-12-08

### Added

- `event-sourcing` skill: when to event source and when not to, CQRS without event sourcing,
  Commanded aggregates, routers and middleware, projections, process managers, event
  versioning and upcasting, GDPR erasure and crypto-shredding, testing and operations. Detail
  lives in five reference files loaded on demand.
- `/elixir-architect:assess-event-sourcing` command.
- `skills/architecture-review/scripts/boundary-check.sh`: a read-only script that reports
  dependency cycles, undeclared references and reaches into another context's internals.
- Claude Code manifests (`.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`), so
  the documented install commands work.
- `LICENSE` (MIT, as already declared in the manifest) and this changelog.
- `skills/elixir/references/anti-patterns.md`, now including the process anti-patterns.

### Changed

- Every skill was rewritten around use: a trigger-focused description, "how to use this
  skill", rules with reasons, working examples, a checklist and example prompts.
- Skills, agent and commands refer to sibling skills by their namespaced name
  (`elixir-architect:<skill>`).
- The agent now also checks data safety (authorisation, personal data, idempotency) in its
  architecture read, and reads project documentation before applying the target architecture.
- Commands no longer pre-approve `Bash`, `Edit` or `Write`. Normal permission prompts apply.
  The agent no longer pins a tool list.

### Fixed

- `oban-messaging`: the cross-context event example used `Phoenix.PubSub`, which is
  at-most-once and could lose events. It now inserts one Oban job per subscriber in the
  producer's transaction.
- `oban-messaging`: both example Oban instances ran a queue named `default` on the same jobs
  table and would have taken each other's jobs. Queues are now prefixed per context.
- `oban-messaging`: configuration updated to Oban 2.24 (`pruner:`, `lifeline:`), the pruner's
  60 second default is called out, and `{:cancel, reason}` replaces the deprecated `:discard`.
- `umbrella-architecture`: an umbrella has no default release. Releases must list their
  applications in the root `mix.exs`.
- `umbrella-architecture`: apps are created from inside `apps/`, and one app's tasks run with
  `mix do --app` (`mix cmd --app` is deprecated).
- `architecture-review` and `modular-monolith`: `mix xref` works per app and cannot show
  cycles between apps. The checks now use compiler warnings, per-app test runs and the
  boundary script for cross-app coupling.
- Documentation links point at current pages.

## 0.1.0

- Initial version: `elixir`, `ddd`, `umbrella-architecture`, `modular-monolith`,
  `oban-messaging` and `architecture-review` skills, the `architecture-engineer` agent, and
  three commands.
