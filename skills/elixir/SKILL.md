---
name: elixir
description: Idiomatic Elixir/Phoenix/OTP patterns — GenServer/Supervisor/Task/Registry choices, supervision and let-it-crash, Phoenix context/controller/LiveView conventions, Ecto changesets and transactions, ExUnit testing. Use when writing, reviewing, or explaining Elixir/Phoenix/OTP code, choosing an OTP building block, or fixing a style/idiom issue.
---

# Elixir / Phoenix / OTP idioms

This skill is language- and framework-level. It has no opinion about bounded contexts or umbrella structure — pair it with `modular-monolith` or `umbrella-architecture` when the question is about *where* code lives, not *how* to write it.

## Core language idioms

- Prefer pattern matching over conditionals; prefer multiple function heads over `cond`/`case` when the branches are really different inputs.
- Use the pipe operator (`|>`) for linear data transformations; don't force a pipe when the intermediate value doesn't read naturally left-to-right.
- Use `with` for a chain of `{:ok, _} | {:error, _}` steps where any failure should short-circuit; give the `else` clause explicit patterns rather than a bare `_ -> ...` catch-all.
- Represent success/failure as tagged tuples (`{:ok, result}` / `{:error, reason}`), not exceptions. Reserve raising for truly exceptional, unrecoverable conditions and for `!`-suffixed convenience functions whose callers have explicitly opted into crashing.
- Keep modules small and named after a single responsibility; a context's public module should read like an interface, not a junk drawer.

## Choosing an OTP building block

Most business logic should be plain functional modules — reaching for a process is a design decision, not a default. Ask "does this need its own identity, mutable state, or concurrency," before introducing one.

- **Plain module/function** — default choice for domain logic, validation, calculations. No process needed.
- **GenServer** — when you need serialized access to mutable state or a long-lived conversation with a client (e.g., a connection, a session, a cache with invalidation logic).
- **Task** — one-off concurrent work you'll await or fire-and-forget; not for anything with ongoing state.
- **Agent** — trivial shared state with no custom logic; if you find yourself adding business rules to an Agent's get/update functions, upgrade it to a GenServer.
- **DynamicSupervisor + Registry** — one process per entity (per user session, per connection, per long-running workflow), started/stopped on demand and looked up by a business key instead of a PID.
- Avoid "GenServer-itis": wrapping ordinary computations in a GenServer for no concurrency/state reason just adds a bottleneck and a new failure mode.

## Supervision and let-it-crash

- Supervision trees express ownership: a supervisor should only supervise processes whose lifecycle it's responsible for.
- Prefer `:one_for_one` unless children are genuinely interdependent (one child's crash makes the others' state meaningless — then `:one_for_all` or `:rest_for_one`).
- Let processes crash on unexpected state rather than defensively coding around every possible bad input; validate at the boundary (changesets, pattern-matched function heads) and trust invariants inside.
- Don't catch/rescue broadly to "keep the process alive" — that hides bugs. Catch narrowly, only where a specific, expected failure needs a specific recovery.

## Phoenix conventions

- Controllers/LiveViews are thin: parse params, call one context function, render/redirect. No business logic in the web layer.
- Context modules (`MyContext.some_function/n`) hold the business logic and are the only thing the web layer (and other contexts) call.
- LiveView owns UI state and process lifecycle for a connected client; it should still delegate business logic to context modules, not inline it in `handle_event`.

## Ecto idioms

- Use changesets for validation and casting at every write boundary, even internal ones — don't trust "it's already validated upstream."
- Wrap multi-step writes that must be atomic in `Ecto.Multi`, not manual transactions with ad hoc rollback logic.
- Keep queries close to the schema they belong to (a `MyContext.Queryable` module or query functions colocated with the context), not scattered inline across callers.
- Preload explicitly; never rely on lazy/implicit association loading in production code paths.

## Testing

- `async: true` by default for ExUnit tests; drop it only when a test has genuine shared/global state (e.g. `Ecto.Adapters.SQL.Sandbox` in non-concurrent mode, global config).
- Test through context public functions, not through internal schema manipulation — the tests should survive an internal refactor.
- Use factories/fixtures for setup, not copy-pasted literal structs, so schema changes have one place to update.
