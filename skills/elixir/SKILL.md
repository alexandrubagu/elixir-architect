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

## Naming conventions

- Predicate functions: `?` suffix for anything returning a boolean (`valid?/1`). `is_` prefix is reserved for guard-safe checks (usable in `when`) and follows Erlang convention — never combine the two (`is_valid?` is wrong; pick one).
- `!` suffix: raises on failure; always pair with a non-bang sibling returning `{:ok, _}/{:error, _}` (or `:ok`/`nil`) rather than shipping only the raising version.
- `_foo`: unused binding. A function named `_foo` is never auto-imported — that's not a privacy mechanism, use `defp` for that. `__foo__` is reserved for compile-time/special-form metadata; don't invent your own dunder names.
- Modules: `CamelCase`, acronyms keep their capitalization (`MyApp.HTTPClient`, not `MyApp.HttpClient`). File path mirrors the module name in `snake_case` (`MyApp.Orders.LineItem` → `lib/my_app/orders/line_item.ex`).
- Some names carry implied semantics — don't fight them by using them for something else: `size` implies O(1) (stored alongside the data), `length` implies an O(n) traversal; `get` returns a default (usually `nil`) on miss, `fetch` returns `{:ok, value} | :error`, `fetch!` raises on miss; `compare` returns `:lt | :eq | :gt`.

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

## Formatting conventions

- One-liners use `do:`; the moment a module has more than one multi-line `def`, don't mix in single-line variants for others — pick one style per module.
- Always parenthesize calls in a pipe chain, including one-arity ones: `string |> String.downcase() |> String.trim()`. Omit `[]` around a trailing keyword-list argument (`f(foo, bar, a: 1)`); never a space before `(`.
- Directive order inside a module: `@moduledoc` (immediately after `defmodule`) → `@behaviour` → `use`/`import`/`require`/`alias` → other module attributes/`defstruct`/`@type`/callbacks → function definitions. Blank line between each group; alphabetize within a group.
- `%{a: 1, b: 2}` when every key is an atom; switch to `%{:a => 1, "b" => 2}` the moment one key isn't.
- Prefer string-concatenation pattern matching (`"prefix" <> rest = value`) over explicit binary/UTF-8 pattern syntax — same result, far more readable.

## Dependency versioning

- For real (non-`in_umbrella`) deps in any app's `mix.exs`, default to `"~> x.y"` — allows minor/patch upgrades, blocks breaking majors. Use the more conservative `"~> 0.x.y"` form for pre-1.0 deps, where minor bumps can break.
- Mark dev/test-only tooling with `only: [:dev, :test]` so it never ships in a release.

## Named anti-patterns (official Elixir docs)

A concrete, named vocabulary for code review — pair with `architecture-review`. Terse by design; see the source docs for full examples. (A fourth official category, process-related anti-patterns, exists but isn't sourced into this skill.)

**Design-related**

| Name | Problem | Fix |
|---|---|---|
| Alternative Return Types | An option flag makes a function's return shape unpredictable | Split into separate functions per shape (`parse/1`, `parse_discard_rest/1`) instead of an option |
| Boolean Obsession | Multiple overlapping boolean fields/params encode one real state ambiguously | Collapse into a single atom/enum field (e.g. `:role` = `:admin` \| `:editor` \| `:default`) |
| Exceptions for Control-Flow | `try/rescue` used for an expected failure path | Return `{:ok, _} / {:error, _}` and branch on it; reserve raising for truly exceptional input |
| Primitive Obsession | Raw strings/ints/floats stand in for a domain concept | Model it as a struct/map with named fields, parsed once at the boundary |
| Unrelated Multi-Clause Function | Clauses of one function name do genuinely different things | Split into separate, distinctly-named functions |
| Using Application Configuration for Libraries | Shared code reads global `Application.get_env`, forcing every caller to the same config | Accept config as an explicit function argument instead |

**Code-related**

| Name | Problem | Fix |
|---|---|---|
| Comments Overuse | Comments explain what the code already says | Rename functions/variables and use `@doc`/`@moduledoc`; keep comments to non-obvious WHY only |
| Complex `else` in `with` | One `else` re-handles every failure from every clause, losing which clause failed | Normalize each step's error shape in its own private function so `with`'s `else` stays trivial |
| Complex Extractions in Clauses | A function head destructures more than it needs to match/guard on | Match only what the head needs; destructure the rest inside the body |
| Dynamic Atom Creation | Atoms built from external input (`String.to_atom/1` on a param) can exhaust the VM atom table | `String.to_existing_atom/1`, or an explicit string→atom mapping function |
| Long Parameter List | Many positional params invite mis-ordered calls | Group into a struct/map/keyword list |
| Namespace Trespassing | A module's name doesn't live under its own app's namespace | Prefix every module with its owning app's namespace — the same rule that keeps bounded contexts from colliding, see `modular-monolith` |
| Non-assertive Map Access | `map[:key]` on a key that must exist turns a real bug into a silent `nil` | Use `map.key` (raises on miss) for required keys; reserve `[]`/pattern-match-or-default for genuinely optional ones |
| Non-assertive Pattern Matching | Defensive fallback clauses swallow unexpected shapes instead of crashing | Match the exact expected shape and let anything else crash |
| Non-assertive Truthiness | `&&`/`\|\|`/`!` used on values already known to be booleans | Use `and`/`or`/`not`, which raise on non-booleans instead of silently coercing |
| Structs with 32+ Fields | At/above 32 fields a struct silently loses Erlang's struct memory optimization and behaves like a plain map | Nest related fields into sub-structs, or split the struct |

**Meta-programming (macros)**

| Name | Problem | Fix |
|---|---|---|
| Compile-time Dependencies | A macro treats its argument as a compile-time dependency even when only used at runtime, forcing needless recompiles | `Macro.expand_literals/2` to push the reference to runtime |
| Large Code Generation | A macro expands to a large code blob per call site, bloating compile time and artifact size | Move logic into a normal function the generated code calls; keep the `quote` block minimal |
| Unnecessary Macros | A macro is used where a plain function would do | Write a function instead |
| `use` Instead of `import` | `use` silently injects code/hooks the reader can't see at the call site | Prefer `import`/`alias`; reserve `use` for when it's genuinely needed, and document what it injects |
| Untracked Compile-time Dependencies | Dynamically built module names (`Module.concat/2`, atom construction) hide a real dependency from the compiler's recompilation tracking | Reference modules explicitly; if dynamic construction is unavoidable, build the name at compile time via `quote`/`unquote` |

## Testing

- `async: true` by default for ExUnit tests; drop it only when a test has genuine shared/global state (e.g. `Ecto.Adapters.SQL.Sandbox` in non-concurrent mode, global config).
- Test through context public functions, not through internal schema manipulation — the tests should survive an internal refactor.
- Use factories/fixtures for setup, not copy-pasted literal structs, so schema changes have one place to update.

## References

- Elixir style guide: https://github.com/christopheradams/elixir_style_guide
- Library guidelines: https://elixir.hexdocs.pm/library-guidelines.html
- Naming conventions: https://elixir.hexdocs.pm/naming-conventions.html
- Anti-pattern taxonomy: https://elixir.hexdocs.pm/what-anti-patterns.html
- Design-related anti-patterns: https://elixir.hexdocs.pm/design-anti-patterns.html
- Code-related anti-patterns: https://elixir.hexdocs.pm/code-anti-patterns.html
- Macro anti-patterns: https://elixir.hexdocs.pm/macro-anti-patterns.html
