# Named Elixir anti-patterns

The catalogue from the official Elixir documentation, condensed to problem and fix. Use the
names in review findings so the author can look up the full example.

Source: https://hexdocs.pm/elixir/what-anti-patterns.html (code, design, process and
meta-programming pages).

## Code

| Name | Problem | Fix |
| --- | --- | --- |
| Comments overuse | Comments restate what the code says | Rename things, use `@doc` and `@moduledoc`, keep comments for the non-obvious why |
| Complex `else` clauses in `with` | One `else` re-handles every failure and hides which step failed | Normalise each step's error in its own private function |
| Complex extractions in clauses | A function head destructures values it does not match or guard on | Match only what selects the clause, destructure the rest in the body |
| Dynamic atom creation | Atoms built from input can exhaust the atom table and crash the VM | `String.to_existing_atom/1` or an explicit mapping function |
| Long parameter list | Many positional arguments invite mis-ordered calls | Group related values into a struct, map or keyword list |
| Namespace trespassing | A module is defined outside its application's namespace | Prefix every module with the owning application's namespace |
| Non-assertive map access | `map[:key]` on a required key turns a bug into a silent `nil` | `map.key` or pattern matching for required keys, `[]` only for optional ones |
| Non-assertive pattern matching | Defensive fallbacks accept shapes the code cannot handle | Match the expected shape and let anything else crash |
| Non-assertive truthiness | `&&`, `\|\|`, `!` on values that are always booleans | `and`, `or`, `not`, which raise on non-booleans |
| Structs with 32 fields or more | The VM stores large structs less efficiently | Nest related fields into sub-structs or split the struct |

## Design

| Name | Problem | Fix |
| --- | --- | --- |
| Alternative return types | An option changes the shape of the return value | One function per return shape |
| Boolean obsession | Several booleans encode one state, allowing impossible combinations | One atom field (`role: :admin \| :editor \| :member`) |
| Exceptions for control-flow | `try/rescue` handles an expected outcome | Return `{:ok, _} \| {:error, _}` and offer a `!` variant |
| Primitive obsession | Strings and integers stand in for domain concepts | A struct with a constructor that validates (`Money.new/2`) |
| Unrelated multi-clause function | Clauses of one function do unrelated things | Separate, distinctly named functions |
| Using application configuration for libraries | Reusable code reads global `Application.get_env/2` | Pass options as function arguments, read config only at the application boundary |

## Process

| Name | Problem | Fix |
| --- | --- | --- |
| Code organization by process | A GenServer or Agent wraps code that has no state or concurrency need | Plain module and functions |
| Scattered process interfaces | Many modules talk to one process directly, each knowing its message and state shape | One module owns the process and exposes a client API |
| Sending unnecessary data | Large structs are copied into messages or closures | Extract and send only the fields the receiver needs |
| Unsupervised processes | Long-running processes started outside a supervision tree | Start every process under a supervisor |

## Meta-programming

| Name | Problem | Fix |
| --- | --- | --- |
| Compile-time dependencies | A macro turns a module argument into a compile-time dependency, causing recompilation cascades | `Macro.expand_literals/2` so the reference stays a runtime dependency |
| Large code generation | A macro expands to a lot of code at every call site | Keep the `quote` small and delegate to a function |
| Unnecessary macros | A macro where a function would do | Write a function |
| `use` instead of `import` | `use` injects code the reader cannot see | Prefer `import` or `alias`, document what a `use` injects |
| Untracked compile-time dependencies | Module names built dynamically hide dependencies from the compiler | Reference modules explicitly |

## Reporting a finding

State the name, the location, the concrete consequence, and the fix:

> Non-assertive map access in `Billing.Invoice.total/1` (`lib/billing/invoice.ex:42`).
> `invoice[:lines]` returns `nil` for a malformed invoice and `Enum.sum/1` then raises far from
> the cause. Use `invoice.lines`.
