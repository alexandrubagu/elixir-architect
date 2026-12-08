---
name: architecture-review
description: Architecture and security review for an Elixir umbrella modular monolith - dependency cycles, undeclared and hidden coupling, access to another context's internals, cross-context Ecto coupling, shared-kernel creep, unsafe Oban usage, event-sourcing mistakes, personal data in events or job args, missing authorisation. Use before merging a cross-context change, after implementing a feature that touches more than one app, when asked to review, audit or "check the boundaries", or to set up boundary checks in CI.
---

# Architecture review

The detection counterpart of `elixir-architect:modular-monolith`. That skill says what the
rules are. This one finds where they are broken, with commands that produce evidence.

## How to run a review

1. **Scope.** The diff (`git diff main...HEAD`), a path, or the whole umbrella. For a diff,
   list the apps touched. More than one app means every section applies.
2. **Collect evidence** with the commands in "Evidence" before reading code. Findings need a
   file and a line.
3. **Walk the checks** below in order. Skip a section only when its subject does not occur in
   the scope (no Oban, no event sourcing).
4. **Report** with the format at the end. Fix what is mechanical. Ask before changing
   ownership or dependency direction.

Review the design, not only the diff: a change can be clean line by line and still put a rule
in the wrong context.

## Evidence

Run from the umbrella root.

```sh
# App dependency graph, cycles, undeclared references, reaches into internals
sh "${CLAUDE_PLUGIN_ROOT}/skills/architecture-review/scripts/boundary-check.sh" \
  --allow 'Persistence\.Repo' .

# Undeclared calls between apps fail compilation of the calling app
mix compile --force --warnings-as-errors

# File-level compile-time cycles inside each app
mix xref graph --format cycles --label compile-connected

# Inside one app: which files depend on a file, and what a file depends on
(cd apps/orders && mix xref graph --sink lib/orders.ex --only-nodes)
(cd apps/billing && mix xref graph --source lib/billing.ex --only-nodes)

# Each context compiles and passes with only its declared dependencies
(cd apps/orders && mix test)
```

If `${CLAUDE_PLUGIN_ROOT}` is not substituted in your environment, the script is at
`scripts/boundary-check.sh` next to this file. It only reads files. It reports `CYCLE`,
`UNDECLARED` and `INTERNAL` findings and exits non-zero on the first two. Its matching is
textual, so confirm each lead by opening the file. Pass `--allow` with a regex for nested
modules that are deliberately public (contract structs, an infrastructure app's `Repo`).

Useful searches:

```sh
# Repo or query use outside the owning context's namespace
grep -rnE 'Repo\.(get|all|one|insert|update|delete|preload|aggregate|transact)' apps/*/lib

# Associations pointing at another context's schema
grep -rnE '(belongs_to|has_many|has_one|many_to_many)' apps/*/lib

# Module names built or passed as data
grep -rnE 'Module\.concat|String\.to_(existing_)?atom|worker: "' apps/*/lib

# Reading another app's configuration
grep -rnE 'Application\.(get_env|fetch_env!?|compile_env!?)\(' apps/*/lib

# Messaging that is not durable
grep -rnE 'PubSub\.(broadcast|local_broadcast)|send\(|Task\.(start|async)' apps/*/lib
```

## Checks

### 1. Dependency direction and cycles

- A `CYCLE` or a Mix "cyclic dependency" error is a blocker. Fix by making one direction an
  integration event, passing the data in from a caller that knows both, or merging the apps.
- The declared graph matches the intended one: infrastructure at the bottom, contexts in the
  middle, web on top. No context depends on a web app. No infrastructure app depends on a
  context.
- A new `in_umbrella` dependency in the diff is a design decision. Is the direction right, and
  was a synchronous dependency needed at all?

### 2. Undeclared and hidden coupling

- Every `UNDECLARED` finding: either declare the dependency (if it is legitimate) or remove
  the reference.
- A module of another context named in a string or atom (an Oban `worker:`, a config value)
  outside the root config is hidden coupling. The compiler cannot see it.
- Reading another app's `Application.get_env`. Config is not a contract.
- Shared process names, ETS tables, PubSub topics or database tables used by two contexts
  without being a documented contract.
- Two contexts depending on the same column meaning or status string by convention.

### 3. Access to internals

- Calls, aliases, struct literals or pattern matches on another context's nested modules
  (`Orders.Schemas.Order`, `Orders.Queries`). Only the public module and its documented
  contract structs may appear.
- A public function that returns an Ecto schema, a changeset meant for another context, or a
  query.
- A web app calling `Repo` or a context's internal module.

### 4. Data ownership

- `Repo` calls or `Ecto.Query` against a schema that belongs to another app.
- Associations, joins, foreign keys or database views across context tables.
- Two apps with migrations for the same table, or raw SQL naming another context's table.
- A new table or rule in the diff: exactly one context owns it. If two could, resolve it with
  `elixir-architect:ddd` first.

### 5. Shared code

- A `shared`, `common`, `core` or `utils` app that contains business rules, branches on which
  context is calling, or grows with every feature.
- The same validation, calculation or state machine implemented in two contexts.
- A "universal" value object that has gained context-specific fields.

### 6. Oban and messaging

Against `elixir-architect:oban-messaging`:

- Jobs inserted outside the transaction that made the change (after it, or from a `Task`).
- Workers that are not idempotent, or that return `:ok` after catching an error.
- Ecto structs, personal data, tokens or credentials in job args.
- One context inserting a job for another context's worker module directly.
- Two Oban instances running a queue with the same name, or a single `default` queue for
  everything.
- `Phoenix.PubSub` or `send/2` carrying something that must happen.
- No `timeout/1` on workers that call the network, no alert on discarded jobs, pruner left at
  its 60 second default.
- A job used where the caller needs the answer now.

### 7. Event sourcing

Only when the scope has Commanded. Against `elixir-architect:event-sourcing`:

- An event's fields, name or module changed without an upcaster and a stored-JSON test.
- `execute/2` with side effects, a clock or a lookup. `apply/2` that can raise.
- A projector or handler whose `name:` changed, or is `__MODULE__` on a moved module.
- Side effects in a projector, or a side-effect handler that would fire on replay.
- A process manager without `error/3` or without a terminal event.
- Another context reading the event store, subscribing to its events, or querying its
  projection tables.
- Domain events published to other contexts unchanged.
- Aggregate state changed without bumping `snapshot_version`.

### 8. Security and privacy

These cross every boundary, so check them in every review:

- **Authorisation at the door.** Each public API function that reads or changes user or tenant
  data takes a scope and enforces it inside the context. A new function without a scope is a
  finding unless it is provably internal.
- **Tenant and owner filters** on every query that returns user data, including list and
  batch functions and read models.
- **No decisions from stale data.** Permission or balance checks against an eventually
  consistent read model.
- **Personal data and secrets** in events, commands, dispatch metadata, job args, logs, error
  reports and integration payloads.
- **Erasure.** New personal data has a path to deletion that covers read models, job args and
  other contexts' copies.
- **Input handling.** Atoms created from input, `binary_to_term` on untrusted data,
  interpolated SQL fragments, `raw/1`, fields cast from params that the caller must not set.
- **Secrets** in committed config instead of `runtime.exs`.
- **Dependencies.** New ones are maintained and have a compatible licence. Run
  `mix deps.audit` and `mix sobelow` when available.

### 9. Operability

- A new async flow can be followed: a correlation id is passed along and logged.
- Failure is visible: an alert exists for the new job or handler getting stuck.
- A new read model can be rebuilt and backfilled.
- Migrations are safe on a live database: concurrent indexes, nullable first, backfill
  separate from schema change.

## Severity

| Level | Meaning | Examples |
| --- | --- | --- |
| Blocker | Breaks a rule the architecture depends on, or risks data loss or exposure | Dependency cycle, cross-context write, job enqueued outside the transaction, personal data in events without an erasure plan, missing authorisation |
| Major | Will cause coupling or incidents soon | Undeclared dependency, schema returned from a public API, non-idempotent worker, renamed handler |
| Minor | Local, cheap to fix | Naming, missing `@doc` on a public function, queue without a context prefix on a new instance |
| Note | An observation or a question for the author | A boundary that looks wrong but needs domain knowledge |

## Report format

Worst first. Every finding has evidence and a concrete fix.

```markdown
## Architecture review: <scope>

Verdict: <ready | ready after fixes | needs redesign>
Apps touched: <list>
Dependency graph: <app -> deps, one per line, changes marked>

### Blockers
1. **<rule broken>**: `<file>:<line>`
   What happens: <the concrete failure this causes>
   Fix: <what to change>

### Major
...

### Minor
...

### Decisions needed from you
- <ownership or direction question, with the options and a recommendation>

### Checked and clean
- <sections that passed, so the reader knows they were looked at>
```

Rules for acting on findings:

- **Fix directly**: a missing `in_umbrella` declaration for a dependency that is clearly
  intended, a stray alias, formatting, a missing queue prefix in new code.
- **Ask first**: anything that changes which context owns data or a rule, reverses a
  dependency, turns a synchronous call into an event, or touches stored events. State the
  options, the trade-off and a recommendation.
- Never weaken a check, add an `--allow` entry, or mark a finding as accepted without saying
  so in the report.

## CI

A minimal gate that keeps the boundaries from eroding:

```yaml
# .github/workflows/architecture.yml
name: architecture
on: [pull_request]
permissions:
  contents: read
jobs:
  boundaries:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          version-file: .tool-versions
          version-type: strict
      - run: mix deps.get
      - run: mix compile --warnings-as-errors
      - run: mix xref graph --format cycles --label compile-connected --fail-above 0
      - run: sh scripts/boundary-check.sh --allow 'Persistence\.Repo' .
      - run: |
          for app in apps/*/; do
            (cd "$app" && mix test) || exit 1
          done
```

Copy `scripts/boundary-check.sh` from this skill into the repository so CI does not depend on
the plugin being installed. Pin action versions to commit SHAs if your organisation requires
it.

## Example prompts

- "Review the architecture of this branch before I open the PR."
- "Audit `apps/billing` for boundary violations."
- "Does anything outside Orders touch the orders tables?"
- "Check this feature for personal data ending up in job args or events."
- "Set up CI so cross-context shortcuts fail the build."

## References

- `mix xref`: https://hexdocs.pm/mix/Mix.Tasks.Xref.html
- `boundary`: https://hexdocs.pm/boundary/Boundary.html
- Sobelow: https://hexdocs.pm/sobelow/readme.html
- OWASP Top 10: https://owasp.org/www-project-top-ten/
- [scripts/boundary-check.sh](scripts/boundary-check.sh)
