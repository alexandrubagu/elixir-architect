---
name: elixir
description: Idiomatic Elixir, Phoenix and OTP for production code. Use when writing, reviewing or refactoring Elixir - choosing between a plain module, GenServer, Task, Agent or DynamicSupervisor, designing a supervision tree, writing Phoenix contexts, controllers or LiveViews, Ecto changesets, queries and transactions, ExUnit tests, or fixing naming, formatting and compiler warnings. Triggers on "is this idiomatic?", "should this be a GenServer?", "why does this process keep restarting?", "review this Elixir code".
---

# Elixir, Phoenix and OTP idioms

Language and framework level guidance. This skill has no opinion on where code lives. For
placement questions use `elixir-architect:modular-monolith` (which context owns it) or
`elixir-architect:umbrella-architecture` (how the apps are wired).

Checked against Elixir 1.20, Phoenix 1.8 and Ecto 3.15 (December 2026). Read the project's
`mix.lock` before relying on a version-specific feature, and look up
`https://hexdocs.pm/<package>` when unsure rather than guessing an API.

## How to use this skill

1. Writing new code: apply the sections below as you write, then run the "Before you finish"
   checklist.
2. Reviewing code: name problems with the vocabulary in
   [references/anti-patterns.md](references/anti-patterns.md), so findings are specific
   ("Non-assertive map access in `Orders.total/1`") instead of vague ("not idiomatic").
3. Deciding whether something needs a process: go straight to "Choosing an OTP building block".

## Core language idioms

- Pattern match in function heads when the clauses handle different shapes of the same thing.
  Use `case` when one function inspects a result.
- Pipe (`|>`) linear transformations of one value. Do not force a pipe when the value changes
  meaning halfway or needs to go in a non-first argument.
- Use `with` for a chain of `{:ok, _} | {:error, _}` steps. Keep `else` trivial: normalise each
  step's error in its own function rather than re-matching every failure in one `else`.
- Return tagged tuples for expected failures. Raise only for bugs and in `!` functions whose
  caller opted into crashing.
- Be assertive: `map.key` and `%{key: value} = map` for required data, `map[:key]` only for
  optional data. Let unexpected shapes crash at the boundary where they enter.
- Parse external input once at the edge (controller, job args, event payload) into structs or
  validated maps. Inner code trusts its inputs.
- Elixir 1.20 infers types for every function and reports dead clauses and impossible calls as
  compiler warnings. Treat them as errors: `mix compile --warnings-as-errors` in CI.

## Naming

- `valid?/1` returns a boolean. `is_valid/1` is reserved for guard-safe checks. Never
  `is_valid?`.
- `fetch/2` returns `{:ok, value} | :error`, `fetch!/2` raises, `get/3` returns a default.
  `size` is O(1), `length` is O(n). Do not reuse these names with different semantics.
- A `!` function has a non-raising sibling.
- Modules are `CamelCase` with acronyms kept upper-case (`MyApp.HTTPClient`). The file path
  mirrors the module name in `snake_case`.
- Every module lives under its application's namespace (`Orders.LineItem`, never `LineItem`).

## Choosing an OTP building block

Processes model runtime concerns (state, concurrency, failure isolation), not code organisation.
Start from a plain module and move down this table only when the row applies.

| Need | Use |
| --- | --- |
| Domain logic, validation, calculation | Plain module and functions |
| One-off concurrent work, awaited or fire-and-forget | `Task` under a `Task.Supervisor` |
| Work that must survive a crash or deploy, or needs retries | An Oban job (see `elixir-architect:oban-messaging`) |
| Serialised access to long-lived state, a connection, a rate limiter | `GenServer` |
| Trivial shared state with no logic | `Agent`, or `:ets` / `:persistent_term` for read-heavy data |
| One process per entity, started on demand | `DynamicSupervisor` + `Registry` |
| Back-pressured data pipeline | `GenStage` / `Broadway` |

Rules that prevent most process bugs:

- A GenServer handles one message at a time. Putting pure computation behind
  `GenServer.call/3` makes it a bottleneck and a single point of failure.
- Never block `init/1` on slow work. Return quickly and use `handle_continue/2`.
- Every process is started by a supervisor. No bare `spawn`, `Task.start` or
  `GenServer.start` in application code.
- Wrap each process behind one module that owns its client API. Callers never send messages or
  call `GenServer.call` directly.
- Send ids and small values between processes, not whole structs or sockets. Messages are
  copied.
- Give `GenServer.call` a timeout you have thought about. The default is 5 seconds and the
  caller crashes when it expires.

## Supervision

- A supervisor supervises only what it owns. Start order is dependency order: Repo, then
  PubSub, then Oban, then the endpoint last so traffic arrives only when everything is up.
- `:one_for_one` by default. `:rest_for_one` when later children depend on earlier ones.
  `:one_for_all` when no child is useful without the others.
- Let it crash on unexpected state. Catch narrowly, only for an expected failure with a specific
  recovery. A broad `rescue` hides the bug and keeps corrupt state alive.
- A crash loop exhausts `max_restarts` and takes the parent down. For anything that talks to an
  external system, add backoff instead of restarting instantly.

## Phoenix

- Controllers and LiveViews stay thin: parse params, call one context function, render. No
  `Repo` calls and no business rules in the web layer.
- Context functions are the only entry point to the domain for the web layer and for other
  contexts.
- Phoenix 1.8 generators pass a scope (`%Scope{user: ...}`) as the first argument of context
  functions. Keep that convention in hand-written functions: every query on tenant or user
  data filters by the scope. Broken access control comes from the one function that forgot.
- LiveView: load data in `mount/3` or `handle_params/3`, keep assigns minimal, use streams for
  large collections, and re-check authorisation in every `handle_event/3`. A client can send
  any event with any payload, whatever the rendered page shows.
- Use verified routes (`~p"/orders/#{order}"`), not string-built paths.

## Ecto

- Every write goes through a changeset. `cast/3` lists exactly the fields the caller may set.
  Fields such as `role`, `owner_id` or `balance` are set with `put_change/3` or `change/2` by
  code, never cast from params.
- Back every `unique_constraint/3` and `foreign_key_constraint/3` with a real database
  constraint. A `validate_*` check alone has a race.
- Multi-step writes that must be atomic use `Repo.transact/2` with a function returning
  `{:ok, _} | {:error, _}`, or an `Ecto.Multi` when the named steps help. No side effects
  (email, HTTP, PubSub) inside the transaction: enqueue an Oban job in the same transaction
  instead.
- Preload explicitly. Use `Repo.preload/2` or a `join` plus `preload` and check for N+1 queries
  in list views.
- Always pin user input: `where: o.id == ^id`. Never interpolate into `fragment/1` or build SQL
  strings.
- Migrations that run against live traffic: add indexes with `concurrently: true` (and
  `@disable_ddl_transaction true`), add columns as nullable first, and split "add column" from
  "backfill" from "add constraint" across deploys.
- Mark sensitive schema fields `redact: true` so they never appear in logs or crash reports.

## Security defaults

- Never create atoms from external input (`String.to_atom/1`, `Jason.decode(keys: :atoms)`).
  Use `String.to_existing_atom/1` or an explicit mapping.
- Never call `:erlang.binary_to_term/1` on untrusted data. If you must, pass `[:safe]`, and
  prefer JSON.
- Never `Code.eval_string/1` or `apply/3` with a module or function name taken from input.
- Secrets come from the environment in `config/runtime.exs`, never from `config/*.exs` files
  committed to the repository.
- Derive `Inspect` with `only:` or `except:` on structs that carry credentials or personal data.
- Compare secrets and tokens with `Plug.Crypto.secure_compare/2`.
- Templates escape by default. Treat every `raw/1` as a finding until proven safe.

## Formatting and dependencies

- `mix format` decides layout. Do not hand-format against it.
- Module body order: `@moduledoc`, `@behaviour`, `use`, `import`, `require`, `alias`, module
  attributes, `defstruct`, types, callbacks, public functions, private functions.
- Depend on `"~> x.y"` for 1.x libraries and `"~> 0.x.y"` for pre-1.0 ones. Mark tooling
  `only: [:dev, :test]` with `runtime: false`.
- Prefer a function over a macro, and `import` or `alias` over `use`.

## Testing

- `use ExUnit.Case, async: true` by default. Drop `async` only for tests that touch global
  state (application env, named processes, shared-mode sandbox).
- Test through the public context API so tests survive internal refactors. Unit-test pure
  functions directly.
- Start processes with `start_supervised!/1` so they stop with the test.
- Replace external systems behind a behaviour with `Mox`. Do not mock modules you own just to
  check that a call happened.
- No `Process.sleep/1` to wait for async work. Use `assert_receive`, Oban's `perform_job/3`, or
  a strongly consistent dispatch.

## Before you finish

```sh
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

If the project has them, also run `mix credo --strict`, `mix dialyzer`, `mix sobelow` (Phoenix
security checks) and `mix deps.audit`.

## Example prompts

- "Should the price cache be a GenServer, an Agent or ETS?"
- "Review `lib/orders/checkout.ex` for idiom and anti-patterns."
- "This `with` has a six-clause `else`. Clean it up."
- "Write the changeset and context function for cancelling an order."
- "Why does my supervisor shut down after a few crashes?"

## References

- [references/anti-patterns.md](references/anti-patterns.md): the named anti-pattern catalogue
  from the official docs (code, design, process, macro) with the fix for each. Load it for any
  code review.
- Naming conventions: https://hexdocs.pm/elixir/naming-conventions.html
- Library guidelines: https://hexdocs.pm/elixir/library-guidelines.html
- Anti-patterns: https://hexdocs.pm/elixir/what-anti-patterns.html
- Phoenix scopes: https://hexdocs.pm/phoenix/scopes.html
- Phoenix security guide: https://hexdocs.pm/phoenix/security.html
